//
//  CameraController.swift
//  FA Tools
//
//  Minimal custom AVFoundation capture session - camera-only, no gallery
//  import, so photos never touch the Photos library. Supports taking
//  multiple shots in one session before the caller commits them to a slot,
//  plus optical/digital zoom exposed in the display multipliers the user
//  expects (0.5x / 1x / 2x).
//
//  Capture orientation (see `rotationCoordinator`): photos are rotated to match
//  how the device is physically held at the moment of the shot, so a frame taken
//  with the device on its side is written out genuinely landscape. Deliberately
//  NOT done by locking the interface orientation of the capture screen: this app
//  is portrait-only on iPhone and, as a multitasking-capable iPad app, can't pin
//  a single screen's interface orientation at all - see CameraCaptureView.
//
//  The same coordinator drives a second, separate angle: the *preview* one, which
//  rotates only what is on screen so the horizon stays level while the interface
//  around it stays portrait. Both angles come from gravity, not from the
//  interface, so neither cares whether the user has auto-rotate switched on.
//

import AVFoundation
import Combine
import SwiftUI
import UIKit

final class CameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "com.faainc.FA-Tools.camera")
    private var captureCompletion: ((UIImage?) -> Void)?
    private var isConfigured = false

    /// Session-queue-owned handle on the active video device. All
    /// `lockForConfiguration()` work goes through this.
    private var captureDevice: AVCaptureDevice?

    /// Gravity-based orientation tracker (iOS 17+). Read immediately before each
    /// shot to rotate the photo connection, which is what makes a photo taken
    /// with the device on its side come out genuinely landscape - correct pixel
    /// dimensions and correct EXIF, not a sideways portrait frame. Without it the
    /// connection keeps AVFoundation's default portrait angle and *every* photo
    /// is written portrait no matter how the device is held. Session-queue owned.
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    /// Held so the KVO registration below stays alive (a dropped
    /// `NSKeyValueObservation` invalidates itself immediately).
    private var rotationObservation: NSKeyValueObservation?
    /// Same, for the *preview* angle - a separate concern from the capture angle
    /// (see `startTrackingOrientation`).
    private var previewRotationObservation: NSKeyValueObservation?

    /// The on-screen preview layer, handed over by `CameraPreview` once the view
    /// exists. Weak because the view owns it. Session-queue owned; the coordinator
    /// needs it to compute a preview angle that accounts for where the layer sits
    /// in the interface.
    private weak var previewLayer: AVCaptureVideoPreviewLayer?

    /// The raw `videoZoomFactor` that corresponds to a **1x** display zoom.
    /// On a virtual multi-camera device (triple / dual-wide) `videoZoomFactor
    /// == 1.0` selects the *widest* constituent lens - the ultra-wide, which
    /// the user thinks of as "0.5x" - so 1x actually lives at the first
    /// virtual-device switch-over factor (2.0 on current hardware). On a
    /// single wide-angle device this stays 1.0. Session-queue owned.
    private var displayZoomBaseline: CGFloat = 1.0

    // MARK: - Zoom (all values are DISPLAY multipliers, e.g. 0.5 / 1 / 2)

    /// Current zoom as the user sees it (a display multiplier), *not* the raw
    /// `AVCaptureDevice.videoZoomFactor`. See `displayZoomBaseline`.
    @Published private(set) var currentZoomFactor: CGFloat = 1.0
    /// Smallest selectable display multiplier (0.5 on ultra-wide-capable
    /// hardware, 1.0 on everything else including the Simulator).
    @Published private(set) var minZoomFactor: CGFloat = 1.0
    /// Largest selectable display multiplier, capped so the UI never offers
    /// absurd digital zoom.
    @Published private(set) var maxZoomFactor: CGFloat = 1.0
    /// The selected back camera, published so the UI can react once the
    /// session finishes configuring on its background queue.
    @Published private(set) var device: AVCaptureDevice?

    /// Whether a shot taken right now would be written landscape, i.e. whether
    /// the device is currently being held on its side. Gates the capture screen:
    /// upright, the shutter is inert and the feed is replaced by a "turn the
    /// device sideways" prompt - the only way to enforce horizontal composition
    /// when the interface itself can't be rotation-locked. Gravity-derived, so it
    /// tracks the physical device whether or not auto-rotate is on. Starts `true`
    /// so the prompt never flashes before the first orientation reading arrives.
    @Published private(set) var isCaptureOrientationLandscape = true

    /// Hard ceiling on offered zoom, in display multipliers.
    private static let maxDisplayZoom: CGFloat = 8.0

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard granted, let self else { return }
            self.sessionQueue.async {
                self.configureSessionIfNeeded()
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    private func configureSessionIfNeeded() {
        guard !isConfigured else { return }
        isConfigured = true

        session.beginConfiguration()
        session.sessionPreset = .photo
        // The in-camera dictation button drives SpeechRecognitionService, which
        // sets its own AVAudioSession category and activates it. If the capture
        // session also manages the app's audio session it will fight those calls
        // (and can silently kill the speech engine's input tap), so opt out. We
        // have no audio input on this session, so nothing here needs it.
        session.automaticallyConfiguresApplicationAudioSession = false

        let selectedDevice = Self.preferredBackCamera()
        if let selectedDevice,
           let input = try? AVCaptureDeviceInput(device: selectedDevice),
           session.canAddInput(input) {
            session.addInput(input)
            captureDevice = selectedDevice
            displayZoomBaseline = Self.displayZoomBaseline(for: selectedDevice)
        }

        if session.canAddOutput(output) {
            session.addOutput(output)
        }

        session.commitConfiguration()

        guard let captureDevice else { return }

        startTrackingOrientation(for: captureDevice)

        let bounds = displayZoomBounds(for: captureDevice)
        // Start at 1x rather than whatever lens videoZoomFactor 1.0 happens to
        // be (the ultra-wide on multi-camera devices).
        let initialDisplay = min(max(1.0, bounds.lowerBound), bounds.upperBound)
        applyRawZoom(displayFactor: initialDisplay, to: captureDevice)

        DispatchQueue.main.async {
            self.device = captureDevice
            self.minZoomFactor = bounds.lowerBound
            self.maxZoomFactor = bounds.upperBound
            self.currentZoomFactor = initialDisplay
        }
    }

    /// Device ladder: prefer the virtual multi-camera devices so the ultra-wide
    /// (0.5x) and telephoto ranges are reachable, then fall back to the plain
    /// wide angle.
    private static func preferredBackCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private static func displayZoomBaseline(for device: AVCaptureDevice) -> CGFloat {
        guard device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
              let firstSwitchOver = device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue,
              firstSwitchOver > 0 else {
            return 1.0
        }
        return CGFloat(firstSwitchOver)
    }

    /// Selectable display-multiplier range for a device.
    private func displayZoomBounds(for device: AVCaptureDevice) -> ClosedRange<CGFloat> {
        let baseline = displayZoomBaseline
        let lower = device.minAvailableVideoZoomFactor / baseline
        let upper = min(device.maxAvailableVideoZoomFactor / baseline, Self.maxDisplayZoom)
        guard upper > lower else { return lower...lower }
        return lower...upper
    }

    /// Sets zoom to `factor`, a **display** multiplier (0.5 / 1 / 2 ...),
    /// clamped to `[minZoomFactor, maxZoomFactor]`.
    func setZoom(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let captureDevice = self.captureDevice else { return }
            let bounds = self.displayZoomBounds(for: captureDevice)
            let clamped = min(max(factor, bounds.lowerBound), bounds.upperBound)
            guard self.applyRawZoom(displayFactor: clamped, to: captureDevice) else { return }
            DispatchQueue.main.async {
                self.currentZoomFactor = clamped
            }
        }
    }

    /// Must be called on `sessionQueue`. Returns whether the device accepted it.
    @discardableResult
    private func applyRawZoom(displayFactor: CGFloat, to device: AVCaptureDevice) -> Bool {
        let raw = min(
            max(displayFactor * displayZoomBaseline, device.minAvailableVideoZoomFactor),
            device.maxAvailableVideoZoomFactor
        )
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = raw
            device.unlockForConfiguration()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Orientation

    /// Handed the live preview layer by `CameraPreview` as soon as the view is
    /// made. The coordinator wants it at init time to compute a preview angle, so
    /// the coordinator is (re)built here rather than waiting - the layer and the
    /// capture device become available in whichever order the view and the
    /// session queue happen to get there first.
    func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.previewLayer = layer
            guard let captureDevice = self.captureDevice else { return }
            self.startTrackingOrientation(for: captureDevice)
        }
    }

    /// Must be called on `sessionQueue`. Idempotent: calling it again (because the
    /// preview layer arrived after the session was configured, or was replaced)
    /// just drops the previous coordinator and its observations.
    ///
    /// Two independent angles come out of the one coordinator:
    ///  - the *capture* angle, read fresh at shutter time to decide the photo's
    ///    pixel orientation (see `capturePhoto`), and published as
    ///    `isCaptureOrientationLandscape` for the UI to gate on;
    ///  - the *preview* angle, applied to the preview layer's own connection so
    ///    the live feed stays horizon-level on screen even though the interface
    ///    around it is pinned portrait.
    /// They are separate connections and separate concerns; neither writes to the
    /// other's.
    private func startTrackingOrientation(for device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator

        publishCaptureOrientation(angle: coordinator.videoRotationAngleForHorizonLevelCapture)
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelCapture,
            options: [.new]
        ) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            self?.publishCaptureOrientation(angle: angle)
        }

        guard let previewLayer else {
            // No layer yet - capture-angle tracking still runs, so the UI's
            // landscape gate works from the first reading regardless.
            previewRotationObservation = nil
            return
        }
        Self.applyPreviewRotation(coordinator.videoRotationAngleForHorizonLevelPreview, to: previewLayer)
        previewRotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.new]
        ) { [weak previewLayer] _, change in
            guard let angle = change.newValue, let previewLayer else { return }
            Self.applyPreviewRotation(angle, to: previewLayer)
        }
    }

    /// Rotates only what is drawn on screen. Hops to main because this touches a
    /// layer's connection and the KVO callback can land on any thread.
    nonisolated private static func applyPreviewRotation(
        _ angle: CGFloat,
        to layer: AVCaptureVideoPreviewLayer
    ) {
        // The layer is only ever *touched* on main - below and in CameraPreview -
        // so handing the reference across is safe even though CALayer isn't
        // Sendable.
        nonisolated(unsafe) let layer = layer
        DispatchQueue.main.async {
            guard let connection = layer.connection,
                  connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }

    /// 0 / 180 degrees mean the sensor's native landscape frame needs no quarter
    /// turn - the device is on its side and the written photo will be landscape.
    /// 90 / 270 mean it's upright and the photo would come out portrait.
    private func publishCaptureOrientation(angle: CGFloat) {
        let isLandscape = angle == 0 || angle == 180
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCaptureOrientationLandscape != isLandscape else { return }
            self.isCaptureOrientationLandscape = isLandscape
        }
    }

    // MARK: - Capture

    func capturePhoto(completion: @escaping (UIImage?) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // Rotate the photo connection to match how the device is physically
            // held, read here rather than cached so it's the orientation that was
            // true at the instant of the shot.
            if let angle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture,
               let connection = self.output.connection(with: .video),
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let settings = AVCapturePhotoSettings()
            self.captureCompletion = completion
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    /// `nonisolated` (and so is the `AVCapturePhotoCaptureDelegate` conformance
    /// it witnesses): AVFoundation calls this back on its own queue, which the
    /// MainActor-isolated default for this target can't honestly claim.
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.captureCompletion?(nil) } }
            return
        }
        // Bake the rotation into the pixels before anyone downstream sees it. The
        // connection angle above arrives as an EXIF orientation tag, and
        // `UIImage.jpegData` (PhotoStorageService.save) does not carry that tag
        // through - a landscape shot would be re-encoded as portrait bytes and
        // then land sideways in the .docx/PDF. Normalizing once here means every
        // consumer - thumbnail strip, storage, export - sees a genuinely
        // landscape bitmap.
        let normalized = Self.normalizingOrientation(image)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.captureCompletion?(normalized) }
        }
    }

    /// Redraws `image` so its `imageOrientation` is `.up` and its pixel buffer
    /// matches its logical size. A no-op for an already-upright image.
    nonisolated private static func normalizingOrientation(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    /// The controller rather than just its session: the layer made here is also
    /// what the rotation coordinator needs in order to keep the live feed
    /// horizon-level (see `attachPreviewLayer`).
    let controller: CameraController

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = controller.session
        // .resizeAspectFill on this full-bleed 19.5:9 layer scaled the 4:3
        // capture frame up to max(), so the viewfinder showed only ~61% of
        // the frame's short axis - users framed shots against a crop the
        // saved photo (always the full 4:3 sensor frame) never actually had.
        // .resizeAspect letterboxes instead, so what's on screen is what
        // gets saved.
        view.videoPreviewLayer.videoGravity = .resizeAspect
        controller.attachPreviewLayer(view.videoPreviewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            // swiftlint:disable:next force_cast
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
