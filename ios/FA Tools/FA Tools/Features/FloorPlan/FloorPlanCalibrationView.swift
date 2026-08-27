//
//  FloorPlanCalibrationView.swift
//  FA Tools
//
//  The direct-manipulation replacement for the original (disliked) four-slider
//  overlay UI: a live satellite map underneath a semi-transparent floor plan
//  image, both manipulable with real touch gestures (pinch/rotate/pan) until
//  the user has visually lined the plan up with the building footprint, then
//  "Lock In Alignment" bakes the current alignment into the floor plan's
//  center_lat/center_lng/meters_per_pixel/rotation_degrees. No numeric sliders.
//
//  Interaction design notes (judgment calls made in the absence of a single
//  correct answer - flagged here for whoever does the first on-device pass):
//   - The map and the floor plan overlay each need their own pinch/pan
//     gestures, but they're stacked in the same screen region, so whichever
//     layer's gestures are "hot" is switched with an explicit two-way toggle
//     ("Map" / "Floor Plan") rather than trying to infer intent from touch
//     location. This sidesteps a real hit-testing problem: once the overlay
//     is scaled up, its (correctly, transform-aware) hit-testing bounds can
//     cover the whole screen and block the map underneath entirely.
//   - Map rotation and pitch are disabled (isRotateEnabled/isPitchEnabled =
//     false) so the map's "up" is always true north. That keeps
//     rotationDegrees meaning exactly one thing (the overlay's rotation
//     relative to true north) instead of conflating it with map bearing.
//   - meters_per_pixel is measured directly: convert two screen points a
//     known distance apart (in points) to map coordinates via
//     MKMapView.convert(_:toCoordinateFrom:) and take the geodesic distance
//     between them. This is robust to whatever zoom level the user leaves the
//     map at, and avoids relying on MKCoordinateRegion span math (which is
//     sensitive to the view's aspect ratio vs the region's aspect ratio).
//

import CoreLocation
import MapKit
import Supabase
import SwiftData
import SwiftUI

struct FloorPlanCalibrationView: View {
    let floorPlan: ProjectFloorPlan
    let project: Project
    /// Called after a successful "Lock In Alignment" save, in place of this
    /// view's own `dismiss()`. This screen is reachable at two different
    /// navigation depths (pushed directly from FloorPlanManagementView, or
    /// pushed from FloorPlanUploadView which is itself pushed from the
    /// management list), and a local `dismiss()` only pops one level - which
    /// left the fresh-upload path stranded on the upload screen. The presenter
    /// supplies whatever unwinding is correct for its own depth; when nil, the
    /// local single-level `dismiss()` is used.
    var onCalibrated: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var overlayImage: UIImage?
    @State private var isLoadingImage = false
    @State private var loadErrorMessage: String?
    @State private var lockInErrorMessage: String?
    @State private var mapView: MKMapView?
    @State private var activeLayer: ActiveLayer = .floorPlan
    @State private var isOverlayHidden = false
    @State private var isSaving = false

    // Committed (gesture-ended) overlay transform, relative to identity =
    // "centered on screen, native size, unrotated".
    @State private var committedOffset: CGSize = .zero
    @State private var committedScale: CGFloat = 1
    @State private var committedRotation: Angle = .zero

    // In-flight gesture deltas.
    @GestureState private var dragTranslation: CGSize = .zero
    @GestureState private var magnifyDelta: CGFloat = 1
    @GestureState private var rotateDelta: Angle = .zero

    private enum ActiveLayer: String, CaseIterable, Identifiable, Hashable {
        case map = "Map"
        case floorPlan = "Floor Plan"
        var id: String { rawValue }
    }

    private let baseDisplayFraction: CGFloat = 0.62 // fraction of screen width at scale = 1

    var body: some View {
        GeometryReader { geo in
            let baseDisplayWidth = geo.size.width * baseDisplayFraction
            ZStack {
                FloorPlanMapView(
                    mapView: $mapView,
                    interactionEnabled: activeLayer == .map,
                    initialCenter: initialMapCenter
                )
                .ignoresSafeArea(edges: [.bottom])

                if let overlayImage {
                    overlayLayer(image: overlayImage, baseDisplayWidth: baseDisplayWidth)
                        .allowsHitTesting(activeLayer == .floorPlan)
                }

                // Fixed reference mark at the exact screen center, independent
                // of overlay position - a stationary landmark to align toward.
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(FAColor.navy.opacity(0.5))
                    .allowsHitTesting(false)

                VStack {
                    topStatusBar
                    Spacer()
                    if isLoadingImage {
                        ProgressView("Loading floor plan…")
                            .padding()
                            .background(FAColor.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    if let loadErrorMessage {
                        Text(loadErrorMessage)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                            .padding(8)
                            .background(FAColor.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    controlPanel(geoSize: geo.size)
                }
                .padding(.bottom, 8)
            }
        }
        .navigationTitle("Calibrate \(floorPlan.levelName)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            LocationWeatherService.shared.requestLocation()
            committedRotation = Angle(degrees: floorPlan.rotationDegrees)
            loadOverlayImageIfNeeded()
        }
        .alert("Couldn't Lock In Alignment", isPresented: Binding(
            get: { lockInErrorMessage != nil },
            set: { if !$0 { lockInErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(lockInErrorMessage ?? "")
        }
    }

    // MARK: - Overlay layer

    private func overlayLayer(image: UIImage, baseDisplayWidth: CGFloat) -> some View {
        let aspect = image.size.height / max(image.size.width, 1)
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: baseDisplayWidth, height: baseDisplayWidth * aspect)
            Circle()
                .fill(FAColor.accentOrange)
                .frame(width: 10, height: 10)
        }
        .opacity(isOverlayHidden ? 0 : 0.6)
        .scaleEffect(currentScale)
        .rotationEffect(currentRotation)
        .offset(currentOffset)
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(rotateGesture)
    }

    private var currentOffset: CGSize {
        CGSize(width: committedOffset.width + dragTranslation.width, height: committedOffset.height + dragTranslation.height)
    }

    private var currentScale: CGFloat { committedScale * magnifyDelta }
    private var currentRotation: Angle { committedRotation + rotateDelta }

    private var dragGesture: some Gesture {
        DragGesture()
            .updating($dragTranslation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                committedOffset.width += value.translation.width
                committedOffset.height += value.translation.height
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .updating($magnifyDelta) { value, state, _ in
                state = value.magnification
            }
            .onEnded { value in
                let candidate = committedScale * value.magnification
                committedScale = min(max(candidate, 0.05), 50)
            }
    }

    private var rotateGesture: some Gesture {
        RotateGesture()
            .updating($rotateDelta) { value, state, _ in
                state = value.rotation
            }
            .onEnded { value in
                committedRotation += value.rotation
            }
    }

    // MARK: - Chrome

    private var topStatusBar: some View {
        VStack(spacing: 8) {
            Picker("Active Layer", selection: $activeLayer) {
                ForEach(ActiveLayer.allCases) { layer in
                    Text(layer.rawValue).tag(layer)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)

            Text(activeLayer == .floorPlan
                 ? "Pinch, drag, and rotate the floor plan to line it up with the satellite image."
                 : "Pan and pinch the satellite map underneath. Switch back to \"Floor Plan\" to keep adjusting the overlay.")
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.top, 8)
        .background(.ultraThinMaterial)
    }

    private func controlPanel(geoSize: CGSize) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("Scale ×\(String(format: "%.2f", committedScale))")
                Spacer()
                Text("Rotation \(Int(normalizedDegrees(committedRotation.degrees)))°")
            }
            .font(FATextStyle.caption)
            .foregroundStyle(FAColor.midGray)

            HStack(spacing: 12) {
                Button(isOverlayHidden ? "Show Floor Plan" : "Peek at Map") {
                    isOverlayHidden.toggle()
                }
                .buttonStyle(FASecondaryButtonStyle())

                Button("Reset") {
                    resetOverlay()
                }
                .buttonStyle(FASecondaryButtonStyle())
            }

            Button {
                lockInAlignment(geoSize: geoSize)
            } label: {
                if isSaving {
                    ProgressView().tint(.white)
                } else {
                    Text("Lock In Alignment")
                }
            }
            .buttonStyle(FAPrimaryButtonStyle())
            .disabled(isSaving || overlayImage == nil)
        }
        .padding(16)
        .background(FAColor.white)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .shadow(color: .black.opacity(0.15), radius: 8, y: -2)
    }

    private func normalizedDegrees(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d
    }

    private func resetOverlay() {
        committedOffset = .zero
        committedScale = 1
        committedRotation = Angle(degrees: floorPlan.rotationDegrees)
    }

    // MARK: - Loading the rendered image

    private var initialMapCenter: CLLocationCoordinate2D? {
        if let lat = floorPlan.centerLat, let lng = floorPlan.centerLng {
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        return LocationWeatherService.shared.lastLocation?.coordinate
    }

    private func loadOverlayImageIfNeeded() {
        guard overlayImage == nil else { return }
        if let fileName = floorPlan.localRenderedImageFileName,
           let image = FloorPlanStorageService.loadImage(fileName: fileName) {
            overlayImage = image
            return
        }
        guard let path = floorPlan.renderedImagePath else {
            loadErrorMessage = "This floor plan has no rendered image yet. Re-upload it from Floor Plan Setup."
            return
        }
        isLoadingImage = true
        Task {
            do {
                let data = try await SupabaseManager.client.storage
                    .from(SupabaseConfig.assetsBucket)
                    .download(path: path)
                guard let image = UIImage(data: data) else {
                    await MainActor.run {
                        loadErrorMessage = "The floor plan image couldn't be read."
                        isLoadingImage = false
                    }
                    return
                }
                let fileName = try? FloorPlanStorageService.saveImageData(data)
                await MainActor.run {
                    if let fileName {
                        floorPlan.localRenderedImageFileName = fileName
                        try? modelContext.save()
                    }
                    overlayImage = image
                    isLoadingImage = false
                }
            } catch {
                await MainActor.run {
                    loadErrorMessage = "Couldn't download the floor plan: \(error.localizedDescription)"
                    isLoadingImage = false
                }
            }
        }
    }

    // MARK: - Lock in

    private func lockInAlignment(geoSize: CGSize) {
        guard let mapView else {
            lockInErrorMessage = "The map isn't ready yet. Wait a moment and try again."
            return
        }
        guard let overlayImage else { return }
        guard mapView.bounds.width > 1, mapView.bounds.height > 1 else {
            lockInErrorMessage = "The map hasn't finished laying out yet. Wait a moment and try again."
            return
        }

        let imageWidthPx = floorPlan.imageWidthPx ?? Double(overlayImage.size.width)
        let imageHeightPx = floorPlan.imageHeightPx ?? Double(overlayImage.size.height)
        guard imageWidthPx > 0, imageHeightPx > 0 else {
            lockInErrorMessage = "This floor plan's image dimensions are missing. Try re-uploading it."
            return
        }

        isSaving = true
        defer { isSaving = false }

        // Overlay's rendered center, in the same point-space as the map view
        // (both fill the same GeometryReader frame, top-left origin at (0,0)).
        let centerPoint = CGPoint(
            x: geoSize.width / 2 + committedOffset.width,
            y: geoSize.height / 2 + committedOffset.height
        )
        let centerCoordinate = mapView.convert(centerPoint, toCoordinateFrom: mapView)

        // Measure meters-per-point at this location by converting a second,
        // known-distance reference point and taking the geodesic distance -
        // robust regardless of the map's current zoom level.
        let referencePoints: CGFloat = 100
        let referencePoint = CGPoint(x: centerPoint.x + referencePoints, y: centerPoint.y)
        let referenceCoordinate = mapView.convert(referencePoint, toCoordinateFrom: mapView)
        let centerLocation = CLLocation(latitude: centerCoordinate.latitude, longitude: centerCoordinate.longitude)
        let referenceLocation = CLLocation(latitude: referenceCoordinate.latitude, longitude: referenceCoordinate.longitude)
        let metersPerPoint = centerLocation.distance(from: referenceLocation) / Double(referencePoints)

        guard metersPerPoint > 0 else {
            lockInErrorMessage = "Couldn't measure the map's scale. Try panning the map slightly and lock in again."
            return
        }

        let baseDisplayWidth = geoSize.width * baseDisplayFraction
        let pointsPerImagePixel = (Double(baseDisplayWidth) / imageWidthPx) * Double(committedScale)
        let metersPerPixel = metersPerPoint * pointsPerImagePixel

        floorPlan.centerLat = centerCoordinate.latitude
        floorPlan.centerLng = centerCoordinate.longitude
        floorPlan.metersPerPixel = metersPerPixel
        floorPlan.rotationDegrees = normalizedDegrees(committedRotation.degrees)
        floorPlan.calibratedAt = .now
        floorPlan.updatedByUserID = AuthService.shared.currentUserID
        floorPlan.updatedAt = .now
        if floorPlan.syncStatus == .synced { floorPlan.syncStatus = .pending }

        try? modelContext.save()
        SyncService.shared.triggerSync()
        if let onCalibrated {
            onCalibrated()
        } else {
            dismiss()
        }
    }
}

// MARK: - MKMapView wrapper

private struct FloorPlanMapView: UIViewRepresentable {
    @Binding var mapView: MKMapView?
    var interactionEnabled: Bool
    var initialCenter: CLLocationCoordinate2D?

    func makeUIView(context: Context) -> MKMapView {
        let view = MKMapView()
        view.mapType = .hybrid
        view.showsUserLocation = true
        view.isRotateEnabled = false
        view.isPitchEnabled = false
        view.showsCompass = false
        view.isScrollEnabled = interactionEnabled
        view.isZoomEnabled = interactionEnabled
        if let initialCenter {
            view.setRegion(
                MKCoordinateRegion(center: initialCenter, latitudinalMeters: 100, longitudinalMeters: 100),
                animated: false
            )
        }
        DispatchQueue.main.async {
            mapView = view
        }
        return view
    }

    func updateUIView(_ uiView: MKMapView, context: Context) {
        uiView.isScrollEnabled = interactionEnabled
        uiView.isZoomEnabled = interactionEnabled
    }
}
