//
//  SpeechRecognitionService.swift
//  FA Tools
//
//  Dictation wrapper around SFSpeechRecognizer + AVAudioEngine, shared by every
//  mic button in the app (DictationButton and CameraCaptureView's in-camera
//  voice note).
//
//  Recognition mode policy: we let the system pick. `requiresOnDeviceRecognition`
//  is deliberately NOT forced on, even when `supportsOnDeviceRecognition` is
//  true, because that flag only reports that the hardware/OS is *capable* of
//  on-device recognition - it does not mean the on-device language model has
//  actually been provisioned. Forcing on-device-only against a missing model
//  produces a session that records happily and then returns an empty
//  transcript, which is indistinguishable from a broken button. iOS already
//  uses the on-device model transparently whenever it is available, and if a
//  server-assisted attempt fails outright we flip `preferOnDeviceNextAttempt`
//  so the next attempt tries the on-device model (and back again if that
//  fails). Net effect: on-device when possible, server-assisted otherwise,
//  never a silent dead end.
//
//  Two device-level conditions are called out specifically rather than folded
//  into a generic failure, because neither is something the user can fix by
//  tapping the button again:
//
//  * Dictation switched off for the whole device. The Speech framework reports
//    this as `kLSRErrorDomain` 201 ("Siri and Dictation are disabled") from the
//    recognition task, or - when a Screen Time / MDM restriction is the cause -
//    as an authorization status of `.restricted`. See
//    `isDeviceDictationDisabled` and `SpeechError.dictationDisabledOnDevice`.
//  * The audio session being taken away mid-session (call, Siri, another app,
//    the app being backgrounded, a route change). Nothing in
//    SFSpeechRecognizer's callbacks reliably reports this, so without the
//    notification observers below an interrupted session leaves the engine dead
//    while `isRecording` stays true - the button sits red and the next tap is
//    rejected as `.alreadyRecording`. See `handleAudioDisruption`.
//

import AVFoundation
import Foundation
import Observation
import Speech
import UIKit

@Observable
final class SpeechRecognitionService: NSObject {
    static let shared = SpeechRecognitionService()

    /// How long `finishAndAwaitTranscript()` waits for the recognizer's final
    /// result after audio input has been closed. The final result usually lands
    /// in a few hundred milliseconds and typically contains the tail of the
    /// utterance that no partial result carried yet, so tearing down
    /// immediately (as the previous implementation did, by cancelling the task)
    /// silently dropped the last words - or the whole thing on a short phrase.
    ///
    /// 3s rather than 2s: a server-assisted session on a weak site connection
    /// (which is exactly where this app gets used) can take longer than 2s to
    /// return the final result. Timing out is not catastrophic - partial results
    /// stream into `transcript` as they arrive, so the watchdog returns the last
    /// partial rather than nothing - but the difference between the last partial
    /// and the final result is the tail of the sentence, which is the part worth
    /// waiting for. The cost of the higher ceiling is only paid when the
    /// recognizer never answers at all.
    private static let finalResultTimeout: TimeInterval = 3.0

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// Resumed by the first final result / error after audio input closes, or by
    /// the watchdog, whichever comes first.
    private var finalContinuation: CheckedContinuation<String, Never>?

    /// Identifies the current recognition session so late callbacks from a
    /// cancelled task (SFSpeechRecognizer reports a cancellation error
    /// asynchronously) can't clobber state belonging to a newer session.
    private var sessionToken = UUID()

    /// Which view started the live session. Lets a view tear down *its own*
    /// session on disappear without ever killing one another view legitimately
    /// owns. Set in `start(owner:)`, cleared in `teardown()`.
    private(set) var activeOwnerID: UUID?

    /// See the file header. Starts `false`, i.e. the first attempt on a fresh
    /// install lets the system choose (server-assisted if that's all that's
    /// ready).
    private var preferOnDeviceNextAttempt = false

    /// Notification observers for the ways the system can pull the audio session
    /// out from under an in-flight session. Registered on `start()`, torn down
    /// with the rest of the session so they can't fire while idle.
    private var audioDisruptionObservers: [NSObjectProtocol] = []

    private(set) var isRecording = false
    /// True between "audio input closed" and "final result received". The UI
    /// should keep showing an active state and refuse new taps while this is set.
    private(set) var isFinishing = false
    private(set) var transcript = ""
    /// Human-readable description of the most recent failure, for the UI to
    /// surface. Cleared on every successful `start()`.
    private(set) var lastErrorMessage: String?

    /// Positive evidence that dictation is switched off for the whole device
    /// rather than for this app - either the OS reported `.restricted`, or a
    /// recognition task failed with `kLSRErrorDomain` 201. Mic buttons dim
    /// themselves while this is set. `refreshDictationAvailability()` recomputes
    /// it, so fixing the setting never requires relaunching the app.
    private(set) var isDictationDisabledOnDevice = false

    var isBusy: Bool { isRecording || isFinishing }

    // MARK: - Authorization

    /// Re-reads the device-level dictation restriction. Reading (as opposed to
    /// requesting) the authorization status never prompts, so this is cheap
    /// enough to call from view lifecycle callbacks and before every attempt.
    ///
    /// Returns `true` if it is worth trying to record at all. Note that a
    /// `false` return is authoritative but a `true` return is not: on current
    /// iOS the Enable Dictation switch being off usually leaves the status at
    /// `.authorized` and only shows up as `kLSRErrorDomain` 201 once a task
    /// runs, which is why that error is also mapped to
    /// `SpeechError.dictationDisabledOnDevice` reactively.
    @discardableResult
    func refreshDictationAvailability() -> Bool {
        // `.restricted` is documented as "the device prevents the app from
        // performing speech recognition" - i.e. a Screen Time / MDM / supervised
        // restriction on Siri & Dictation, not a per-app permission decision.
        let restricted = SFSpeechRecognizer.authorizationStatus() == .restricted
        // Deliberately clears a flag latched by a previous 201: the user may have
        // just come back from Settings, and re-checking is free while a stuck
        // "disabled" state would be permanent.
        if restricted != isDictationDisabledOnDevice {
            isDictationDisabledOnDevice = restricted
        }
        return !restricted
    }

    /// Requests speech-recognition + microphone permission. On denial,
    /// `lastErrorMessage` says which one was refused.
    func requestAuthorization() async -> Bool {
        let speechStatus = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        switch speechStatus {
        case .authorized:
            break
        case .restricted:
            // Not a permission the user can grant from the app's Settings page -
            // dictation is off device-wide, so say that instead of pointing at
            // the microphone toggle.
            isDictationDisabledOnDevice = true
            lastErrorMessage = SpeechError.dictationDisabledOnDevice.localizedDescription
            return false
        case .denied, .notDetermined:
            lastErrorMessage = "Speech recognition permission was not granted."
            return false
        @unknown default:
            lastErrorMessage = "Speech recognition permission was not granted."
            return false
        }

        let micStatus = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
        if !micStatus {
            lastErrorMessage = "Microphone permission was not granted."
        }
        return micStatus
    }

    // MARK: - Recording

    func start(owner: UUID) throws {
        if isBusy {
            // Only one mic is ever visible at a time in this app, so a live session
            // at this point is an orphan from a screen the user already left.
            // Reclaiming beats throwing `.alreadyRecording`, which users read as
            // "the app is broken" and cannot clear without backgrounding.
            teardown()
        }
        guard let recognizer else { throw failed(with: .recognizerUnsupported) }
        // Cheapest check first, and the only one that catches a device-wide
        // restriction before we bother activating an audio session.
        guard refreshDictationAvailability() else {
            throw failed(with: .dictationDisabledOnDevice)
        }
        // Note this does NOT catch the Enable Dictation switch being off:
        // `isAvailable` tracks recognizer readiness (locale assets, network), and
        // stays true on a device with dictation disabled. That case arrives later
        // as kLSRErrorDomain 201 in the task's error callback.
        guard recognizer.isAvailable else { throw failed(with: .recognizerUnavailable) }

        lastErrorMessage = nil
        transcript = ""
        sessionToken = UUID()
        let token = sessionToken

        do {
            // Matches Apple's SpokenWord sample: record category, measurement
            // mode (no input processing/AGC applied to the buffers the
            // recognizer sees), activated before the engine's input node is
            // touched so the node reports the real hardware format.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode

            let bufferRequest = SFSpeechAudioBufferRecognitionRequest()
            bufferRequest.shouldReportPartialResults = true
            bufferRequest.taskHint = .dictation
            // Automatic punctuation (iOS 16+). Without it the recognizer only emits
            // punctuation for the literal spoken commands ("period", "full stop"),
            // which is what users read as "punctuation doesn't work".
            bufferRequest.addsPunctuation = true
            // See the file header for why this is never unconditionally true.
            bufferRequest.requiresOnDeviceRecognition =
                preferOnDeviceNextAttempt && recognizer.supportsOnDeviceRecognition
            let usedOnDevice = bufferRequest.requiresOnDeviceRecognition

            audioEngine = engine
            request = bufferRequest

            // The result handler is invoked on the Speech framework's own queue.
            // Only Sendable values (String / Bool) cross back to the main actor;
            // the non-Sendable result and error objects are unwrapped here.
            task = recognizer.recognitionTask(with: bufferRequest) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let errorMessage = error.map { Self.describe($0) }
                let dictationDisabled = error.map { Self.isDeviceDictationDisabled($0) } ?? false
                Task { @MainActor in
                    self?.handleRecognition(
                        token: token,
                        text: text,
                        isFinal: isFinal,
                        errorMessage: errorMessage,
                        dictationDisabled: dictationDisabled,
                        usedOnDevice: usedOnDevice
                    )
                }
            }

            // Read the format immediately before installing the tap: if another
            // app owns the input, or the session failed to give us a real route,
            // this comes back as 0 Hz / 0 channels and `installTap` raises an
            // Objective-C exception (a hard crash, not a throw).
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw SpeechError.audioInputUnavailable
            }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                bufferRequest.append(buffer)
            }

            engine.prepare()
            try engine.start()

            // Only now is the session genuinely live. Setting this earlier (as
            // the previous implementation did) meant a throw from
            // `engine.start()` left `isRecording == true` forever, after which
            // every later `start()` hit an early `return` and did nothing - the
            // button looked live but no audio was ever captured.
            isRecording = true
            activeOwnerID = owner
            observeAudioDisruptions(for: engine)
        } catch {
            lastErrorMessage = Self.describe(error)
            teardown()
            throw error
        }
    }

    /// Closes audio input, waits briefly for the recognizer's final result, then
    /// tears down and returns the transcript. Preferred over `stop()` anywhere
    /// an `await` is possible.
    @discardableResult
    func finishAndAwaitTranscript() async -> String {
        guard isBusy else { return transcript }

        if isRecording { closeAudioInput() }
        guard task != nil else {
            teardown()
            return transcript
        }

        isFinishing = true
        let token = sessionToken
        let text = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            guard finalContinuation == nil else {
                continuation.resume(returning: transcript)
                return
            }
            finalContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.finalResultTimeout * 1_000_000_000))
                guard let self, self.sessionToken == token else { return }
                self.resumeFinalContinuation()
            }
        }
        teardown()
        return text
    }

    /// Synchronous stop for contexts that cannot await (e.g. `onDisappear`).
    /// Returns whatever has been transcribed so far and discards the pending
    /// final result, so prefer `finishAndAwaitTranscript()`.
    @discardableResult
    func stop() -> String {
        let finalTranscript = transcript
        teardown()
        return finalTranscript
    }

    /// Ends the session started by `owner`, if that session is still the live
    /// one. Safe to call from `onDisappear` on any screen: a no-op when the
    /// service is idle or when someone else owns the session.
    /// Returns whatever was transcribed so far so callers can commit it rather
    /// than lose it.
    @discardableResult
    func stopIfOwned(by owner: UUID) -> String? {
        guard isBusy, activeOwnerID == owner else { return nil }
        return stop()
    }

    // MARK: - Internals

    private func handleRecognition(
        token: UUID,
        text: String?,
        isFinal: Bool,
        errorMessage: String?,
        dictationDisabled: Bool,
        usedOnDevice: Bool
    ) {
        // Ignore callbacks belonging to an already-finished session.
        guard token == sessionToken else { return }

        if let text, !text.isEmpty {
            transcript = text
        }
        guard isFinal || errorMessage != nil else { return }

        if let errorMessage, transcript.isEmpty {
            if dictationDisabled {
                // Device-wide setting, not a recognition-mode problem: record it
                // so the mic buttons can dim, and do NOT flip
                // `preferOnDeviceNextAttempt` - neither mode can succeed while
                // dictation is off, and flipping would only mis-steer the next
                // attempt that happens after the user fixes the setting.
                isDictationDisabledOnDevice = true
                lastErrorMessage = SpeechError.dictationDisabledOnDevice.localizedDescription
            } else {
                lastErrorMessage = errorMessage
                // A session that produced literally nothing is our only signal
                // that the chosen recognition mode isn't usable right now, so try
                // the other one next time (on-device model missing -> use the
                // server; no network -> use the on-device model).
                preferOnDeviceNextAttempt = !usedOnDevice
            }
        }

        resumeFinalContinuation()
        // The recognizer ended the session by itself (final result, timeout, or
        // error) while we still thought we were recording - clean up so the
        // service can't wedge, and let observers of `isRecording` react.
        if isRecording { teardown() }
    }

    /// Stops feeding the recognizer without cancelling it, so the final result
    /// can still arrive.
    private func closeAudioInput() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        isRecording = false
    }

    private func teardown() {
        // Invalidate the session first: `task.cancel()` below delivers an error
        // callback asynchronously, which must not be mistaken for a real failure.
        sessionToken = UUID()

        stopObservingAudioDisruptions()
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        audioEngine = nil
        request = nil
        task = nil
        isRecording = false
        isFinishing = false
        activeOwnerID = nil
        resumeFinalContinuation()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resumeFinalContinuation() {
        guard let continuation = finalContinuation else { return }
        finalContinuation = nil
        continuation.resume(returning: transcript)
    }

    // MARK: - Audio session disruptions

    /// Watches for the system taking the microphone away mid-session. All three
    /// notifications are delivered on the main queue, i.e. on the same actor as
    /// every other mutation of this object's state.
    private func observeAudioDisruptions(for engine: AVAudioEngine) {
        stopObservingAudioDisruptions()
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        audioDisruptionObservers = [
            // Phone call, Siri, another app claiming the input, and (on most
            // paths) the app being suspended.
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard rawType == AVAudioSession.InterruptionType.began.rawValue else { return }
                self?.handleAudioDisruption(.interrupted)
            },
            // The audio server restarted; every engine and tap is now stale.
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                self?.handleAudioDisruption(.configurationChanged)
            },
            // Route change (headphones/Bluetooth in or out) invalidates the input
            // node's format, after which the installed tap can go silent without
            // the recognizer ever reporting an error.
            center.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: .main
            ) { [weak self] _ in
                self?.handleAudioDisruption(.configurationChanged)
            },
            // Backgrounding does not always surface as an interruption, and a
            // `.record` session has no background mode to keep running under.
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.handleAudioDisruption(.backgrounded)
            }
        ]
    }

    private func stopObservingAudioDisruptions() {
        guard !audioDisruptionObservers.isEmpty else { return }
        audioDisruptionObservers.forEach(NotificationCenter.default.removeObserver(_:))
        audioDisruptionObservers = []
    }

    /// Ends a session the system has already broken, keeping whatever partial
    /// transcript arrived before it broke.
    ///
    /// Only acts while `isRecording`: once audio input has been closed and we are
    /// merely waiting for the final result, `AVAudioEngineConfigurationChange`
    /// can fire as a side effect of our own teardown, and reacting to it would
    /// cut the final result short.
    private func handleAudioDisruption(_ disruption: AudioDisruption) {
        guard isRecording else { return }
        // Only explain if there is nothing to show for the session; if partial
        // results already landed they get committed and an alert would be noise.
        if transcript.isEmpty {
            lastErrorMessage = disruption.message
        }
        // No point waiting for a final result - the recognizer's audio source is
        // gone. Tearing down clears `isRecording`, which is what un-sticks every
        // mic button (they observe `isBusy`) and lets the next tap start fresh
        // instead of being rejected as `.alreadyRecording`.
        teardown()
    }

    private enum AudioDisruption {
        case interrupted
        case backgrounded
        case configurationChanged

        var message: String {
            switch self {
            case .interrupted:
                return "Dictation stopped because a call, Siri, or another app took over the microphone. Tap the mic to start again."
            case .backgrounded:
                return "Dictation stopped because the app went to the background. Tap the mic to start again."
            case .configurationChanged:
                return "Dictation stopped because the audio route changed (headphones or Bluetooth connecting or disconnecting). Tap the mic to start again."
            }
        }
    }

    // MARK: - Errors

    /// Records `error` as the reason dictation could not start and hands it back
    /// for the caller to throw, so the message is available both to the thrower's
    /// `catch` and to callers that only read `lastErrorMessage`.
    private func failed(with error: SpeechError) -> SpeechError {
        lastErrorMessage = error.localizedDescription
        return error
    }

    /// True when `error` means dictation is switched off for the whole device.
    ///
    /// `kLSRErrorDomain` is the (private) Local Speech Recognition domain and 201
    /// is its "Siri and Dictation are disabled" code - the error a recognition
    /// task fails with when Settings > General > Keyboard > Enable Dictation is
    /// off. `kAFAssistantErrorDomain` 1700 is the equivalent from the assistant
    /// stack on some iOS versions. Both are matched by string/number because
    /// neither framework exposes a public constant.
    nonisolated private static func isDeviceDictationDisabled(_ error: Error) -> Bool {
        let nsError = error as NSError
        switch (nsError.domain, nsError.code) {
        case ("kLSRErrorDomain", 201), ("kAFAssistantErrorDomain", 1700):
            return true
        default:
            return false
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if let speechError = error as? SpeechError, let description = speechError.errorDescription {
            return description
        }
        if isDeviceDictationDisabled(error) {
            return SpeechError.dictationDisabledOnDevice.localizedDescription
        }
        let nsError = error as NSError
        return "\(nsError.localizedDescription) (\(nsError.domain) \(nsError.code))"
    }

    enum SpeechError: LocalizedError, Equatable {
        case alreadyRecording
        case recognizerUnsupported
        case recognizerUnavailable
        case audioInputUnavailable
        /// Dictation is off for the device, not for this app. See
        /// `isDeviceDictationDisabled` and `refreshDictationAvailability()`.
        case dictationDisabledOnDevice

        var errorDescription: String? {
            switch self {
            case .alreadyRecording:
                return "Another dictation is already running. Stop that one first."
            case .recognizerUnsupported:
                return "Speech recognition isn't supported for English (US) on this device."
            case .recognizerUnavailable:
                // The device-disabled case has its own message now, so this one no
                // longer has to hedge between "no network" and "dictation is off".
                return "Speech recognition is unavailable right now. Check your internet connection and try again."
            case .audioInputUnavailable:
                return "The microphone isn't available right now. Close anything else that may be using it (a call, another recording app) and try again."
            case .dictationDisabledOnDevice:
                // The system's own text for kLSRErrorDomain 201 is "Siri and
                // Dictation are disabled": accurate but it names no setting, and
                // it points at Siri, which is not what has to be turned on. Hence
                // the override.
                return "Dictation is turned off on this device. Turn on Settings > General > Keyboard > Enable Dictation, then try again. If that switch is greyed out, Siri & Dictation are blocked under Settings > Screen Time > Content & Privacy Restrictions."
            }
        }
    }
}
