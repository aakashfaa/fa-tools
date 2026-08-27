//
//  CameraCaptureView.swift
//  FA Tools
//
//  Full-screen capture UI: take one or more shots in a single session,
//  review/delete before committing, then hand the batch back to the caller
//  (which writes them to a photo slot). Camera-only - no gallery picker.
//  Also offers zoom (discrete 0.5x/1x/2x pills + pinch) and an in-camera
//  voice note that is dictated on-device while photos are being taken and
//  returned alongside the images.
//
//  Landscape-only, enforced at the camera layer rather than the interface layer
//  (the app is portrait-locked and stays that way): while the device is held
//  upright the feed is blanked behind a "turn the device sideways" prompt and the
//  shutter is disabled, and both come back the instant it is turned. In landscape
//  the live feed itself is rotated to stay horizon-level inside the portrait
//  frame - see CameraController's rotation coordinator for both halves.
//
//  When the floor being captured has a calibrated plan (`floorPlan` non-nil),
//  it additionally previews the auto-generated location reference live in the
//  bottom-right - a zoomed crop of that plan with a dot at the current GPS fix
//  (LocationSnippetRenderer). The preview exists so the user can *judge the dot*
//  before committing: indoor GPS is an assist, not ground truth. With no
//  calibrated plan for the floor the whole affordance is absent rather than
//  shown disabled.
//
//  The switch beside it is a *display* switch, not a recording switch: the
//  reference is always generated and always handed back whenever a calibrated
//  plan and a fix exist, so the record of where an item was is never silently
//  discarded. The switch writes straight through to the report's
//  `includeLocationPhotos` preference, which is the one gate
//  FieldReportItem.showsLocationColumn reads to decide whether the reference is
//  printed in the preview and the exported .docx.
//

import CoreLocation
import SwiftUI

/// What a capture session hands back: the shots, (optionally) the voice note
/// dictated while they were taken, and the auto-generated map snippet for the
/// item's `.location` slot whenever one could be rendered. Callers are free to
/// ignore either of the latter two.
struct CaptureResult {
    var images: [UIImage]
    var transcript: String
    var locationSnippet: UIImage?
}

struct CameraCaptureView: View {
    /// The calibrated plan for the floor being captured, or nil when the floor
    /// has none - which switches the location-snippet affordance off entirely.
    let floorPlan: ProjectFloorPlan?
    let onFinish: (CaptureResult) -> Void

    /// `showLocationReferenceInReport` is the report's own display preference,
    /// bound through rather than copied: flipping the in-camera switch has to be
    /// the same edit the report detail screen makes, otherwise the user would be
    /// setting something that quietly disagrees with what the report prints. It
    /// never gates *recording* - see `finish()`. Defaults to a constant for the
    /// callers with no report in hand (and no floor plan, hence no switch).
    init(
        floorPlan: ProjectFloorPlan? = nil,
        showLocationReferenceInReport: Binding<Bool> = .constant(true),
        onFinish: @escaping (CaptureResult) -> Void
    ) {
        self.floorPlan = floorPlan
        self.onFinish = onFinish
        _showLocationReferenceInReport = showLocationReferenceInReport
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = CameraController()
    @State private var capturedImages: [UIImage] = []
    @State private var isCapturing = false
    /// Set while `finish()` is flushing an in-flight voice note, so the submit
    /// button can't be tapped twice during that window.
    @State private var isSubmitting = false

    // Voice note state. Dictation lives here (rather than inside a reusable
    // button) so that submitting while still recording can flush the in-flight
    // transcript into the result.
    private var speech: SpeechRecognitionService { SpeechRecognitionService.shared }
    @State private var ownerID = UUID()
    @State private var voiceNote = ""
    @State private var isDictating = false
    @State private var isFinishingDictation = false
    @State private var dictationBaseText = ""
    @State private var micPermissionDenied = false
    @State private var dictationErrorMessage: String?
    /// Whether `dictationErrorMessage` is the device-wide-disabled explanation,
    /// so the alert can be titled honestly instead of blaming the attempt.
    @State private var dictationErrorIsDeviceDisabled = false

    // Pinch-to-zoom anchor: the zoom factor when the gesture began.
    @State private var zoomAtGestureStart: CGFloat?

    // Location-snippet state. Only ever exercised when `floorPlan != nil`.
    private var locationService: LocationWeatherService { LocationWeatherService.shared }
    /// Whether the recorded reference is *printed*. Never consulted when
    /// deciding what to capture.
    @Binding private var showLocationReferenceInReport: Bool
    /// Most recent successful render - what `finish()` hands back.
    @State private var locationSnippet: UIImage?
    @State private var isRenderingSnippet = false
    /// Fix the current `locationSnippet` was rendered for, for the
    /// moved-far-enough-to-bother test below.
    @State private var snippetCoordinate: CLLocationCoordinate2D?
    /// A fix arrived but produced no snippet, and there's no earlier render to
    /// fall back on - so the placeholder can say so instead of spinning forever.
    /// Now genuinely rare: LocationSnippetRenderer clamps an off-the-footprint
    /// point to the raster's edge rather than bailing, so this means the plan
    /// isn't calibrated or its raster couldn't be loaded (purged local copy while
    /// offline), not merely "the dot would have landed off the plan".
    @State private var snippetUnavailable = false

    private static let zoomMatchTolerance: CGFloat = 0.05
    /// How far the device has to have moved before re-rendering the preview.
    /// Rendering is a full raster decode + crop + draw, and consecutive fixes
    /// routinely jitter a metre or two while standing still, so sub-threshold
    /// updates would burn work to produce a visually identical image.
    private static let snippetRefreshDistanceMeters: CLLocationDistance = 2
    /// CLLocationManager.requestLocation() delivers a single fix, so the preview
    /// is kept "live" by re-asking on this cadence for as long as the camera is
    /// open. Slow enough to be cheap, fast enough to track walking to the wall
    /// you're about to photograph.
    private static let locationPollInterval: Duration = .seconds(5)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(controller: controller)
                .ignoresSafeArea()
                .gesture(magnifyGesture)
                // Blanked, not unmounted, while the device is upright: the layer
                // stays attached so the feed is already running and already
                // rotated the instant the device is turned back.
                .opacity(controller.isCaptureOrientationLandscape ? 1 : 0)
                .allowsHitTesting(controller.isCaptureOrientationLandscape)

            portraitPrompt

            VStack {
                topBar
                Spacer()
                voiceNoteBanner
                zoomControl
                if !capturedImages.isEmpty {
                    thumbnailStrip
                }
                shutterBar
            }
        }
        // Anchored to the corner rather than stacked with the bottom chrome: as a
        // sibling in that VStack the panel was shoved upward whenever the
        // voice-note banner appeared or grew, so the one element the user is
        // supposed to be able to glance at in a fixed place kept moving.
        .overlay(alignment: .bottomTrailing) { locationSnippetPanel }
        // Keep asking for a fresh fix while the camera is open (see
        // locationPollInterval). Cancelled automatically when this view goes
        // away; skipped entirely for a floor with no calibrated plan, so no
        // location work happens where the feature doesn't exist.
        .task {
            guard floorPlan != nil else { return }
            while !Task.isCancelled {
                locationService.requestLocation()
                do {
                    try await Task.sleep(for: Self.locationPollInterval)
                } catch {
                    return
                }
            }
        }
        // Re-runs on each new fix (and once on appear). Reading `lastLocation`
        // here is what registers this view as an observer of the @Observable
        // service; the distance test inside does the actual throttling.
        .task(id: locationService.lastLocation) {
            await refreshLocationSnippet()
        }
        .onAppear {
            controller.start()
            // Never prompts; just reflects a device-level dictation restriction on
            // the mic button before the user taps it, and re-checks every time this
            // screen comes back so a trip to Settings takes effect immediately.
            speech.refreshDictationAvailability()
        }
        .onDisappear {
            controller.stop()
            // Unconditional, owner-scoped: the previous `if isDictating` guard only
            // covered sessions this screen started, so a session started by a
            // DictationButton on the screen underneath survived the dismissal.
            if isDictating {
                commitDictation(speech.stopIfOwned(by: ownerID) ?? "", notifyIfEmpty: false)
            } else {
                speech.stopIfOwned(by: ownerID)
            }
        }
        .alert("Microphone Access Needed", isPresented: $micPermissionDenied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Enable microphone and speech recognition access in Settings to dictate a voice note.")
        }
        .alert(
            dictationErrorIsDeviceDisabled ? "Dictation Is Turned Off" : "Dictation Didn't Work",
            isPresented: Binding(
                get: { dictationErrorMessage != nil },
                set: {
                    if !$0 {
                        dictationErrorMessage = nil
                        dictationErrorIsDeviceDisabled = false
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(dictationErrorMessage ?? "")
        }
        // The recognizer can stop on its own (final result, one-minute limit, or
        // an error); don't leave the mic button stuck in its recording state.
        .onChange(of: speech.isBusy) { _, isBusy in
            guard !isBusy, isDictating, !isFinishingDictation else { return }
            commitDictation(speech.transcript)
        }
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(.black.opacity(0.5))
                    .clipShape(Circle())
            }
            Spacer()
            if !capturedImages.isEmpty {
                Text("\(capturedImages.count) captured")
                    .font(FATextStyle.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.5))
                    .clipShape(Capsule())
            }
        }
        .padding()
    }

    /// Stands in for the live feed while the device is upright. Photos are written
    /// to match the device's physical orientation at the moment of the shot (see
    /// CameraController), so a frame taken upright genuinely *is* portrait -
    /// rather than hint at that and let it happen anyway, the feed is blanked and
    /// the shutter is inert until the device is turned. The interface itself can't
    /// be pinned to landscape for one screen (portrait-only on iPhone; iPad
    /// ignores per-screen orientation requests for multitasking-capable apps), so
    /// this camera-level gate is the lock. It clears itself the moment the device
    /// is physically turned - `isCaptureOrientationLandscape` is gravity-driven,
    /// so there is nothing to tap and auto-rotate needn't be on.
    ///
    /// Non-interactive so the chrome layered over it - the close button above all
    /// - stays reachable while the prompt is up.
    @ViewBuilder private var portraitPrompt: some View {
        if !controller.isCaptureOrientationLandscape {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 44, weight: .semibold))
                    Text("Turn the device sideways")
                        .font(FATextStyle.sectionTitle)
                    Text("Photos are taken in landscape. Rotate the device to bring the camera back.")
                        .font(FATextStyle.body)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .foregroundStyle(.white)
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Turn the device sideways to take a photo")
        }
    }

    // MARK: - Zoom

    /// Discrete levels are display multipliers, matched against whatever the
    /// active device actually supports - a single-lens device (or the
    /// Simulator) has no ultra-wide, so 0.5x is simply not offered.
    private var zoomLevels: [CGFloat] {
        var levels: [CGFloat] = []
        if controller.minZoomFactor <= 0.5 + Self.zoomMatchTolerance {
            levels.append(0.5)
        }
        levels.append(1.0)
        if controller.maxZoomFactor >= 2.0 - Self.zoomMatchTolerance {
            levels.append(2.0)
        }
        return levels
    }

    private var isOnDiscreteZoomLevel: Bool {
        zoomLevels.contains { abs($0 - controller.currentZoomFactor) < Self.zoomMatchTolerance }
    }

    @ViewBuilder private var zoomControl: some View {
        if zoomLevels.count > 1 {
            VStack(spacing: 6) {
                if !isOnDiscreteZoomLevel {
                    Text(zoomLabel(controller.currentZoomFactor))
                        .font(FATextStyle.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.5))
                        .clipShape(Capsule())
                }
                HStack(spacing: 8) {
                    ForEach(zoomLevels, id: \.self) { level in
                        zoomPill(level)
                    }
                }
                .padding(6)
                .background(.black.opacity(0.4))
                .clipShape(Capsule())
            }
            .padding(.bottom, 12)
        }
    }

    private func zoomPill(_ level: CGFloat) -> some View {
        let isActive = abs(level - controller.currentZoomFactor) < Self.zoomMatchTolerance
        return Button {
            controller.setZoom(level)
        } label: {
            Text(zoomLabel(level))
                .font(FATextStyle.caption)
                .foregroundStyle(isActive ? .black : .white)
                .frame(width: 42, height: 32)
                .background(isActive ? Color.white : Color.white.opacity(0.15))
                .clipShape(Capsule())
        }
        .accessibilityLabel("\(zoomLabel(level)) zoom")
    }

    private func zoomLabel(_ factor: CGFloat) -> String {
        if abs(factor.rounded() - factor) < 0.05 {
            return "\(Int(factor.rounded()))x"
        }
        return String(format: "%.1fx", factor)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let anchor = zoomAtGestureStart ?? controller.currentZoomFactor
                if zoomAtGestureStart == nil { zoomAtGestureStart = anchor }
                // setZoom clamps to the device's supported range on every update.
                controller.setZoom(anchor * value.magnification)
            }
            .onEnded { _ in
                zoomAtGestureStart = nil
            }
    }

    // MARK: - Location snippet

    /// Live preview of the auto-generated location reference, bottom-right, with
    /// the switch that decides whether it's printed (it is always kept).
    /// Entirely absent - not disabled - when the floor has no calibrated plan.
    @ViewBuilder private var locationSnippetPanel: some View {
        if floorPlan != nil {
            VStack(alignment: .trailing, spacing: 8) {
                locationSnippetPreview
                locationSnippetToggle
            }
            .padding(.trailing, 16)
            .padding(.bottom, locationSnippetBottomInset)
        }
    }

    /// The panel is corner-anchored now, so it has to step over the bottom chrome
    /// explicitly instead of being laid out above it. Every term is a known
    /// height of something full-width (or, in the zoom control's case, centered
    /// and therefore unavoidable on a narrow screen) that the panel would
    /// otherwise cover:
    ///  - `shutterBar`: 24pt bottom padding + the 84pt shutter ring.
    ///  - the review row, once there are photos: 16pt spacing + the ~48pt "Use N
    ///    Photos" button + the 76pt thumbnail strip.
    ///  - `zoomControl`, allowed its *tallest* form (the live "1.7x" readout
    ///    appears mid-pinch) so the panel holds still while pinching.
    private var locationSnippetBottomInset: CGFloat {
        var inset: CGFloat = 24 + 84
        if !capturedImages.isEmpty {
            inset += 16 + 48 + 76
        }
        if zoomLevels.count > 1 {
            inset += 84
        }
        return inset + 12
    }

    /// Trailing space the corner-anchored panel occupies, reserved by the
    /// full-width banners above it so their text never runs underneath it. Sized
    /// off the toggle capsule, the panel's widest element (a 12pt caption label +
    /// a 51pt switch + padding) plus the panel's own 16pt trailing inset.
    private var locationPanelReservedWidth: CGFloat { floorPlan == nil ? 0 : 212 }

    private var locationSnippetPreview: some View {
        ZStack {
            if let locationSnippet {
                Image(uiImage: locationSnippet)
                    .resizable()
                    // Fill, uniformly scaled and centered, then clipped by the
                    // rounded rect below. The renderer now guarantees the dot is
                    // dead-center of its output (white-filling any overhang past
                    // the raster's edge rather than panning the window), so the
                    // only job left here is not to re-introduce an offset: a
                    // uniform centered scale keeps the dot in the middle of this
                    // frame whatever the crop looked like.
                    .scaledToFill()
                    .opacity(showLocationReferenceInReport ? 1 : 0.4)
            } else {
                VStack(spacing: 6) {
                    if snippetUnavailable {
                        Image(systemName: "mappin.slash")
                        Text("No map fix")
                    } else {
                        ProgressView().tint(.white)
                        Text("Locating…")
                    }
                }
                .font(FATextStyle.caption)
                .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: 100, height: 100)
        .background(.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(.white.opacity(0.35), lineWidth: 1)
        )
        .accessibilityLabel("Location reference preview")
    }

    /// Display-only, and worded to say so: the reference is recorded either way,
    /// so wording that implied "add" (i.e. that turning it off means no record)
    /// would be a lie about what the switch does.
    private var locationSnippetToggle: some View {
        Toggle(isOn: $showLocationReferenceInReport) {
            Text("Show in Report")
                .font(FATextStyle.caption)
                .foregroundStyle(.white)
        }
        .toggleStyle(SwitchToggleStyle(tint: FAColor.accentOrange))
        // Compact enough to sit in the corner instead of stretching the row.
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.55))
        .clipShape(Capsule())
    }

    /// Renders (or re-renders) the preview for the current fix. Skipped when
    /// there is no calibrated plan, no fix yet, a render already in flight, or
    /// the device hasn't moved far enough to change the picture.
    @MainActor
    private func refreshLocationSnippet() async {
        guard let floorPlan, let location = locationService.lastLocation else { return }
        guard !isRenderingSnippet else { return }
        if let snippetCoordinate, locationSnippet != nil {
            let previous = CLLocation(latitude: snippetCoordinate.latitude, longitude: snippetCoordinate.longitude)
            guard previous.distance(from: location) >= Self.snippetRefreshDistanceMeters else { return }
        }

        let coordinate = location.coordinate
        isRenderingSnippet = true
        let image = await LocationSnippetRenderer.render(
            floorPlan: floorPlan,
            gpsLat: coordinate.latitude,
            gpsLng: coordinate.longitude
        )
        isRenderingSnippet = false

        if let image {
            locationSnippet = image
            snippetCoordinate = coordinate
            snippetUnavailable = false
        } else if locationSnippet == nil {
            // Keep an earlier good render if there is one - one bad fix
            // shouldn't blank a preview the user was just reading.
            snippetUnavailable = true
        }
    }

    // MARK: - Voice note

    private var isDictationActive: Bool { isDictating || isFinishingDictation }

    /// Dictation is off for the whole device. The mic button stays tappable so a
    /// tap can re-check the setting (and explain it again if it is still off)
    /// rather than being a dead control with no stated reason.
    private var isDictationDeviceDisabled: Bool {
        !isDictationActive && speech.isDictationDisabledOnDevice
    }

    @ViewBuilder private var voiceNoteBanner: some View {
        let liveText = isDictating ? speech.transcript : voiceNote
        if isDictating || !voiceNote.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isDictating {
                        Circle()
                            .fill(FAColor.destructive)
                            .frame(width: 8, height: 8)
                        Text("Recording voice note")
                    } else {
                        Image(systemName: "waveform")
                        Text("Voice note")
                    }
                    Spacer()
                    if !isDictating && !voiceNote.isEmpty {
                        Button("Clear") { voiceNote = "" }
                            .font(FATextStyle.caption)
                            .foregroundStyle(.white)
                    }
                }
                .font(FATextStyle.caption)
                .foregroundStyle(.white.opacity(0.8))

                if !liveText.isEmpty {
                    Text(liveText)
                        .font(FATextStyle.body)
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .background(.black.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.trailing, locationPanelReservedWidth)
            .padding(.bottom, 12)
        } else if isDictationDeviceDisabled {
            // There is room for a real hint here (unlike the compact
            // DictationButton), so say why the mic is greyed out without making
            // the user tap it first.
            HStack(spacing: 8) {
                Image(systemName: "mic.slash.fill")
                Text("Voice notes need Settings > General > Keyboard > Enable Dictation turned on.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(FATextStyle.caption)
            .foregroundStyle(.white.opacity(0.85))
            .padding(12)
            .background(.black.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.trailing, locationPanelReservedWidth)
            .padding(.bottom, 12)
        }
    }

    private var micButton: some View {
        let isActive = isDictationActive
        let isDisabledOnDevice = isDictationDeviceDisabled
        return Button {
            Task { await toggleDictation() }
        } label: {
            Image(systemName: isActive ? "waveform" : (isDisabledOnDevice ? "mic.slash.fill" : "mic.fill"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(isDisabledOnDevice ? .white.opacity(0.5) : .white)
                .frame(width: 56, height: 56)
                .background(isActive ? FAColor.destructive : Color.white.opacity(0.18))
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(.white.opacity(isActive ? 0.9 : 0.4), lineWidth: 2)
                )
                .opacity(isFinishingDictation ? 0.6 : 1)
        }
        .disabled(isFinishingDictation)
        .accessibilityLabel(
            isDictating
                ? "Stop voice note"
                : (isDisabledOnDevice ? "Voice note unavailable" : "Record voice note")
        )
        .accessibilityHint(isDisabledOnDevice ? "Dictation is turned off in this device's settings" : "")
    }

    private func toggleDictation() async {
        if isDictating {
            await finishDictation()
        } else {
            guard await speech.requestAuthorization() else {
                // A device-wide restriction is not something the user can grant on
                // this app's Settings page, so don't send them there.
                if speech.isDictationDisabledOnDevice {
                    showDictationFailure(
                        speech.lastErrorMessage
                            ?? SpeechRecognitionService.SpeechError.dictationDisabledOnDevice.localizedDescription,
                        isDeviceDisabled: true
                    )
                } else {
                    micPermissionDenied = true
                }
                return
            }
            dictationBaseText = voiceNote
            do {
                try speech.start(owner: ownerID)
                isDictating = true
            } catch {
                isDictating = false
                isFinishingDictation = false
                // Never fail silently: an unchanged screen is exactly what the
                // user reads as "the voice button doesn't work".
                showDictationFailure(
                    error.localizedDescription,
                    isDeviceDisabled: (error as? SpeechRecognitionService.SpeechError) == .dictationDisabledOnDevice
                )
            }
        }
    }

    private func showDictationFailure(_ message: String, isDeviceDisabled: Bool) {
        dictationErrorIsDeviceDisabled = isDeviceDisabled
        dictationErrorMessage = message
    }

    /// Closes audio input, waits for the recognizer's final result, then folds
    /// the transcript into `voiceNote`.
    private func finishDictation(notifyIfEmpty: Bool = true) async {
        isFinishingDictation = true
        let finalText = await speech.finishAndAwaitTranscript()
        isFinishingDictation = false
        commitDictation(finalText, notifyIfEmpty: notifyIfEmpty)
    }

    /// Folds a finished transcript into `voiceNote` and leaves the recording state.
    private func commitDictation(_ finalText: String, notifyIfEmpty: Bool = true) {
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            voiceNote = dictationBaseText
            if notifyIfEmpty {
                // Also the path that reports kLSRErrorDomain 201: the recognition
                // task delivers that as an error with no transcript at all.
                showDictationFailure(
                    speech.lastErrorMessage
                        ?? "No speech was recognized. Try again, and speak after the mic button turns red.",
                    isDeviceDisabled: speech.isDictationDisabledOnDevice
                )
            }
        } else {
            voiceNote = dictationBaseText.isEmpty ? trimmed : "\(dictationBaseText) \(trimmed)"
        }
        isDictating = false
    }

    // MARK: - Capture

    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(capturedImages.enumerated()), id: \.offset) { index, image in
                    ZStack(alignment: .topTrailing) {
                        // Fit, not fill: a 4:3 shot in a square frame was being
                        // sliced, which reads as "the app cropped my photo"
                        // even though the export never does. The mat behind it
                        // makes the letterboxed edges look deliberate against
                        // the black camera chrome.
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                            .background(Color.white.opacity(0.15))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Button {
                            capturedImages.remove(at: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .offset(x: 4, y: -4)
                    }
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 76)
    }

    private var shutterBar: some View {
        VStack(spacing: 16) {
            ZStack {
                shutterButton
                HStack {
                    micButton
                    Spacer()
                }
                .padding(.horizontal, 28)
            }

            if !capturedImages.isEmpty {
                Button {
                    Task { await finish() }
                } label: {
                    Text(
                        isSubmitting
                            ? "Finishing Voice Note…"
                            : "Use \(capturedImages.count) Photo\(capturedImages.count == 1 ? "" : "s")"
                    )
                }
                .buttonStyle(FAPrimaryButtonStyle())
                .disabled(isSubmitting)
                .padding(.horizontal, 32)
            }
        }
        .padding(.bottom, 24)
    }

    /// Landscape-only (see `portraitPrompt`): upright, the shot would be written
    /// portrait, so the shutter goes dim and inert rather than quietly taking one.
    private var canCapture: Bool {
        controller.isCaptureOrientationLandscape && !isCapturing
    }

    private var shutterButton: some View {
        Button {
            isCapturing = true
            controller.capturePhoto { image in
                isCapturing = false
                if let image { capturedImages.append(image) }
            }
        } label: {
            Circle()
                .fill(.white)
                .frame(width: 72, height: 72)
                .overlay(
                    Circle()
                        .stroke(.white.opacity(0.6), lineWidth: 4)
                        .frame(width: 84, height: 84)
                )
                .opacity(canCapture ? 1 : 0.35)
        }
        .disabled(!canCapture)
        .accessibilityLabel("Take photo")
        .accessibilityHint(
            controller.isCaptureOrientationLandscape
                ? ""
                : "Turn the device sideways to take a photo"
        )
    }

    private func finish() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        // Flush an in-flight recording so a voice note is never lost by
        // submitting while still talking - and wait for the recognizer's final
        // result, which is what carries the tail of the sentence. No
        // empty-transcript alert here: the screen is about to dismiss.
        if isDictating { await finishDictation(notifyIfEmpty: false) }
        // The most recent successful render, handed back unconditionally. The
        // switch above decides whether the reference is *printed*, never whether
        // it is recorded: where an item was is a fact about the capture, and a
        // display preference that silently threw it away would leave no way to
        // get it back later short of re-visiting the site. `locationSnippet` is
        // always nil for a floor with no calibrated plan, so there is nothing to
        // gate on floorPlan here either.
        onFinish(CaptureResult(images: capturedImages, transcript: voiceNote, locationSnippet: locationSnippet))
        dismiss()
    }
}
