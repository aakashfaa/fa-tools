//
//  DictationButton.swift
//  FA Tools
//
//  Reusable mic button: tap to start dictation, tap again to stop and append the
//  transcript to the bound text. Partial results stream into the bound text
//  while recording, so the user can see it working. Used for general notes and
//  for line item title/description during capture.
//
//  Every failure path is surfaced in an alert - a mic button that visibly does
//  nothing is indistinguishable from a broken app, which is exactly how the
//  original silent `print()`-only error handling presented on device.
//
//  When dictation is switched off for the whole device the button shows a
//  slashed mic on a muted background. It stays tappable on purpose: the tap
//  re-checks the restriction (so it just works if the user has been to Settings
//  since) and otherwise repeats the exact instructions in the alert, which is
//  more useful than an inert control with no explanation.
//

import SwiftUI

struct DictationButton: View {
    @Binding var text: String
    /// Optional external mirror of "is this button actively recording or
    /// finishing", so the screen holding the bound text field can disable it
    /// while dictation is live. Otherwise typing into the field while a
    /// partial result lands gets silently overwritten - see `apply(_:)`.
    /// Defaults to a plain constant for call sites that don't need it.
    var isDictating: Binding<Bool>

    init(text: Binding<String>, isDictating: Binding<Bool> = .constant(false)) {
        _text = text
        self.isDictating = isDictating
    }

    private var speech: SpeechRecognitionService { SpeechRecognitionService.shared }
    @State private var ownerID = UUID()
    @State private var isRecording = false
    @State private var isFinishing = false
    @State private var baseText = ""
    @State private var permissionDenied = false
    @State private var errorMessage: String?
    /// Whether `errorMessage` is the device-wide-disabled explanation, so the
    /// alert can be titled honestly instead of blaming the attempt.
    @State private var errorIsDeviceDisabled = false

    private var isActive: Bool { isRecording || isFinishing }
    /// Dictation is off device-wide. Shown as a disabled-looking button rather
    /// than a hidden one so the reason is discoverable.
    private var isDeviceDisabled: Bool { !isActive && speech.isDictationDisabledOnDevice }

    var body: some View {
        Button {
            Task { await toggle() }
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(buttonBackground)
                .clipShape(Circle())
                .opacity(isFinishing ? 0.6 : 1)
        }
        .disabled(isFinishing)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(isDeviceDisabled ? "Dictation is turned off in this device's settings" : "")
        // Reads the (never-prompting) authorization status so a device-level
        // restriction is reflected before the first tap, and re-checked on every
        // appearance so returning from Settings re-enables the button.
        .task { speech.refreshDictationAvailability() }
        // The one path that was missing entirely: popping this screen, or covering
        // it, left the shared service recording forever, after which every later
        // mic tap failed with `.alreadyRecording`. Commit rather than discard -
        // partials are already in `text`, this only preserves the tail.
        .onDisappear {
            guard let salvaged = speech.stopIfOwned(by: ownerID) else { return }
            isRecording = false
            isFinishing = false
            let trimmed = salvaged.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { apply(trimmed) }
        }
        // Mirrors this button's active state outward so the screen holding the
        // bound text field can disable it while dictation is live (see the
        // `isDictating` doc comment above).
        .onChange(of: isActive) { _, newValue in
            isDictating.wrappedValue = newValue
        }
        .alert("Microphone Access Needed", isPresented: $permissionDenied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Enable microphone and speech recognition access in Settings to dictate notes.")
        }
        .alert(
            errorIsDeviceDisabled ? "Dictation Is Turned Off" : "Dictation Didn't Work",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: {
                    if !$0 {
                        errorMessage = nil
                        errorIsDeviceDisabled = false
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        // Stream partial results into the field so the user gets immediate proof
        // the mic is live instead of having to trust the button colour.
        .onChange(of: speech.transcript) { _, partial in
            guard isRecording, !partial.isEmpty else { return }
            apply(partial)
        }
        // The recognizer can end a session on its own (final result, one-minute
        // limit, or an error). Keep the button's state in sync so it can never be
        // stuck showing "recording" against a service that already stopped.
        .onChange(of: speech.isBusy) { _, isBusy in
            guard !isBusy, isRecording, !isFinishing else { return }
            isRecording = false
            commit(speech.transcript)
        }
    }

    private var iconName: String {
        if isActive { return "waveform" }
        return isDeviceDisabled ? "mic.slash.fill" : "mic.fill"
    }

    private var buttonBackground: Color {
        if isActive { return FAColor.destructive }
        return isDeviceDisabled ? FAColor.midGray : FAColor.accentOrange
    }

    private var accessibilityLabelText: String {
        if isRecording { return "Stop dictation" }
        return isDeviceDisabled ? "Dictation unavailable" : "Dictate"
    }

    private func toggle() async {
        if isRecording {
            isFinishing = true
            let finalText = await speech.finishAndAwaitTranscript()
            isRecording = false
            isFinishing = false
            commit(finalText)
        } else {
            guard await speech.requestAuthorization() else {
                // A device-wide restriction is not a permission the user can grant
                // from this app's Settings page, so it needs the actionable
                // message instead of "enable access in Settings".
                if speech.isDictationDisabledOnDevice {
                    showFailure(
                        speech.lastErrorMessage
                            ?? SpeechRecognitionService.SpeechError.dictationDisabledOnDevice.localizedDescription,
                        isDeviceDisabled: true
                    )
                } else {
                    permissionDenied = true
                }
                return
            }
            baseText = text
            do {
                try speech.start(owner: ownerID)
                isRecording = true
            } catch {
                isRecording = false
                isFinishing = false
                showFailure(
                    error.localizedDescription,
                    isDeviceDisabled: (error as? SpeechRecognitionService.SpeechError) == .dictationDisabledOnDevice
                )
            }
        }
    }

    private func commit(_ transcribed: String) {
        let trimmed = transcribed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // Nothing was recognized. Say so - previously the field just didn't
            // change, which read as "the button doesn't work". This is also the
            // path that reports kLSRErrorDomain 201, which the recognition task
            // delivers as an error with no transcript.
            showFailure(
                speech.lastErrorMessage
                    ?? "No speech was recognized. Try again, and speak after the button turns red.",
                isDeviceDisabled: speech.isDictationDisabledOnDevice
            )
            return
        }
        apply(trimmed)
    }

    private func showFailure(_ message: String, isDeviceDisabled: Bool) {
        errorIsDeviceDisabled = isDeviceDisabled
        errorMessage = message
    }

    /// Replaces the field with the pre-recording text plus the transcript so far.
    private func apply(_ transcribed: String) {
        text = baseText.isEmpty ? transcribed : "\(baseText) \(transcribed)"
    }
}
