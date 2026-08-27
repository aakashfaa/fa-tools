//
//  FloorPlanPinPlacementView.swift
//  FA Tools
//
//  Placing a pin on the floor plan IS how a line item gets its location
//  reference. The user taps (or drags) a point on the level's calibrated plan
//  and saves; that produces a .location-slot FieldReportItemPhoto whose image is
//  a tight map snippet cropped around the pin (LocationSnippetRenderer), plus
//  the floorLevel/floorX/floorY that snippet was cropped at. That per-item
//  snippet is the ONLY map the report prints - there is no whole-plan section -
//  and there is no camera in this flow, nor a "pin an existing photo" step.
//
//  Saving REPLACES the item's existing location reference rather than adding
//  another one: the item is in one place, so the newest pin is the answer. See
//  savePin().
//
//  If the item's floor has a GPS-calibrated plan, FloorPlanGeoreferencingService
//  seeds the pin at the device's current fix so the user usually only nudges it.
//  Indoor GPS is only ever an assist (5-20m accuracy, no floor signal) - the
//  point the user leaves the pin at is always what gets saved.
//
//  Public entry point: FloorPlanPinPlacementView(item:project:), pushed from
//  LineItemCaptureView's Location Reference "Place Pin" button.
//

import CoreLocation
import Supabase
import SwiftData
import SwiftUI

struct FloorPlanPinPlacementView: View {
    let item: FieldReportItem
    let project: Project

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var overlayImage: UIImage?
    @State private var containerSize: CGSize = .zero
    @State private var pinDisplayPosition: CGPoint?
    @State private var dragStartPinPosition: CGPoint?
    @State private var isLoadingImage = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showingManagement = false

    private var matchingFloorPlan: ProjectFloorPlan? {
        guard let level = item.levelName, !level.isEmpty else { return nil }
        return project.floorPlans.first { $0.levelName == level }
    }

    private var imagePixelSize: CGSize {
        guard let floorPlan = matchingFloorPlan,
              let w = floorPlan.imageWidthPx, let h = floorPlan.imageHeightPx else {
            return overlayImage?.size ?? .zero
        }
        return CGSize(width: w, height: h)
    }

    private var displaySize: CGSize {
        fitSize(imagePixelSize: imagePixelSize, in: containerSize)
    }

    var body: some View {
        Group {
            if let floorPlan = matchingFloorPlan, floorPlan.isCalibrated {
                canvasContent(floorPlan: floorPlan)
            } else {
                emptyState(floorPlanUploaded: matchingFloorPlan != nil)
            }
        }
        .navigationTitle("Place Pin")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") { savePin() }
                        .disabled(pinDisplayPosition == nil)
                }
            }
        }
        .sheet(isPresented: $showingManagement) {
            NavigationStack {
                FloorPlanManagementView(project: project)
            }
        }
    }

    // MARK: - Empty state

    /// Normally unreachable - LineItemCaptureView checks
    /// `item.calibratedFloorPlan` and sends the user straight to floor plan setup
    /// instead of pushing this view. Kept as the backstop for the plan being
    /// deleted or un-calibrated while this screen is already open, offering the
    /// same destination rather than a dead end.
    private func emptyState(floorPlanUploaded: Bool) -> some View {
        ContentUnavailableView {
            Label("No Calibrated Floor Plan", systemImage: "map.slash")
        } description: {
            Text(floorPlanUploaded
                 ? "A floor plan was uploaded for \"\(item.levelName ?? "this level")\" but hasn't been aligned to GPS yet."
                 : "No floor plan has been uploaded yet for \"\(item.levelName ?? "this level")\".")
        } actions: {
            Button("Open Floor Plan Setup") { showingManagement = true }
                .buttonStyle(FAPrimaryButtonStyle())
        }
    }

    // MARK: - Canvas

    private func canvasContent(floorPlan: ProjectFloorPlan) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemGroupedBackground)

                if let overlayImage {
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: overlayImage)
                            .resizable()
                            .frame(width: displaySize.width, height: displaySize.height)
                            .onTapGesture(coordinateSpace: .local) { location in
                                pinDisplayPosition = clampToBounds(location, in: displaySize)
                            }

                        if let pinDisplayPosition {
                            PinMarkerView()
                                .position(pinDisplayPosition)
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            if dragStartPinPosition == nil {
                                                dragStartPinPosition = pinDisplayPosition
                                            }
                                            guard let start = dragStartPinPosition else { return }
                                            let candidate = CGPoint(
                                                x: start.x + value.translation.width,
                                                y: start.y + value.translation.height
                                            )
                                            self.pinDisplayPosition = clampToBounds(candidate, in: displaySize)
                                        }
                                        .onEnded { _ in dragStartPinPosition = nil }
                                )
                        }
                    }
                    .frame(width: displaySize.width, height: displaySize.height)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                } else if isLoadingImage {
                    ProgressView("Loading floor plan…").frame(width: geo.size.width, height: geo.size.height)
                }

                if let errorMessage {
                    VStack {
                        Spacer()
                        Text(errorMessage)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                            .padding(8)
                            .background(FAColor.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Spacer().frame(height: 24)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                containerSize = geo.size
                loadImageIfNeeded(floorPlan: floorPlan)
            }
            .onChange(of: geo.size) { _, newValue in containerSize = newValue }
        }
    }

    // MARK: - Loading

    private func loadImageIfNeeded(floorPlan: ProjectFloorPlan) {
        guard overlayImage == nil else { return }
        if let fileName = floorPlan.localRenderedImageFileName,
           let image = FloorPlanStorageService.loadImage(fileName: fileName) {
            overlayImage = image
            placeInitialPinIfNeeded(floorPlan: floorPlan)
            return
        }
        guard let path = floorPlan.renderedImagePath else {
            errorMessage = "This floor plan has no rendered image yet."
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
                        errorMessage = "The floor plan image couldn't be read."
                        isLoadingImage = false
                    }
                    return
                }
                let savedFileName = try? FloorPlanStorageService.saveImageData(data)
                await MainActor.run {
                    if let savedFileName {
                        floorPlan.localRenderedImageFileName = savedFileName
                        try? modelContext.save()
                    }
                    overlayImage = image
                    isLoadingImage = false
                    placeInitialPinIfNeeded(floorPlan: floorPlan)
                }
            } catch {
                await MainActor.run {
                    errorMessage = "Couldn't load the floor plan image: \(error.localizedDescription)"
                    isLoadingImage = false
                }
            }
        }
    }

    /// Seeds the pin from the device's current fix when there is one, so the
    /// common case is a nudge rather than hunting for the right room. Otherwise
    /// leaves it nil - the user places it manually with a tap, and Save stays
    /// disabled until they do, so nothing is ever saved at a guessed point.
    private func placeInitialPinIfNeeded(floorPlan: ProjectFloorPlan) {
        guard pinDisplayPosition == nil else { return }
        guard let location = LocationWeatherService.shared.lastLocation,
              let suggestedPixel = FloorPlanGeoreferencingService.pixelCoordinate(
                  for: location.coordinate.latitude,
                  gpsLng: location.coordinate.longitude,
                  on: floorPlan
              )
        else { return }
        // A fix that maps outside the plan's own pixel space means the user
        // isn't on this footprint (wrong building, or a wildly bad fix). Seeding
        // a clamped edge pin there would look deliberate, so seed nothing and
        // let the tap speak - same reasoning as LocationSnippetRenderer's
        // out-of-bounds bail.
        guard suggestedPixel.x >= 0, suggestedPixel.y >= 0,
              suggestedPixel.x <= imagePixelSize.width, suggestedPixel.y <= imagePixelSize.height
        else { return }
        pinDisplayPosition = imagePixelToDisplayPoint(suggestedPixel)
    }

    // MARK: - Save

    /// Turns the placed pin into the item's location reference: renders the map
    /// snippet centered on it, writes it through the same PhotoStorageService
    /// path a camera shot takes, and records the pixel point on the new photo so
    /// the strip can mark it as pinned and a later edit can re-crop from the
    /// same coordinates.
    ///
    /// Replaces rather than appends. An item is in exactly one place, so a
    /// second .location entry alongside the first isn't extra information - it's
    /// two answers to one question, with nothing to say which is current. The
    /// existing entries (the auto-captured snippet from the camera, or an
    /// earlier pin) are deleted first, so Place Pin always lands one reference
    /// in the same slot position instead of growing the strip.
    private func savePin() {
        guard let floorPlan = matchingFloorPlan, let pinDisplayPosition, !isSaving else { return }
        let pixelPoint = displayPointToImagePixel(pinDisplayPosition)

        isSaving = true
        errorMessage = nil
        Task {
            let snippet = await LocationSnippetRenderer.render(floorPlan: floorPlan, pixelPoint: pixelPoint)
            await MainActor.run {
                guard let snippet, let fileName = try? PhotoStorageService.save(image: snippet) else {
                    isSaving = false
                    errorMessage = "Couldn't create the location reference from this pin. Please try again."
                    return
                }

                // Clear the item's current reference(s) first - only once the new
                // snippet is safely on disk, so a failed render above can never
                // leave the item with nothing. Same delete path as
                // LineItemCaptureView.deletePhoto: drop the local file too, or
                // it outlives its record.
                for existing in item.photos(in: .location) {
                    if let existingFileName = existing.localFileName {
                        PhotoStorageService.delete(fileName: existingFileName)
                    }
                    modelContext.delete(existing)
                }

                // Same construction as LineItemCaptureView.addPhotos, plus the
                // pin coordinates. GPS is tagged for consistency with camera
                // photos; it is not what the snippet is drawn from - the pin is.
                let location = LocationWeatherService.shared.lastLocation
                let photo = FieldReportItemPhoto(
                    item: item,
                    slot: .location,
                    sortOrder: 0,
                    localFileName: fileName,
                    gpsLat: location?.coordinate.latitude,
                    gpsLng: location?.coordinate.longitude,
                    createdByUserID: AuthService.shared.currentUserID ?? UUID()
                )
                photo.floorLevel = floorPlan.levelName
                photo.floorX = Double(pixelPoint.x)
                photo.floorY = Double(pixelPoint.y)
                modelContext.insert(photo)

                item.updatedAt = .now
                if item.syncStatus == .synced { item.syncStatus = .pending }
                try? modelContext.save()
                SyncService.shared.triggerSync()
                isSaving = false
                dismiss()
            }
        }
    }

    // MARK: - Geometry helpers

    private func fitSize(imagePixelSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return containerSize
        }
        let scale = min(containerSize.width / imagePixelSize.width, containerSize.height / imagePixelSize.height)
        return CGSize(width: imagePixelSize.width * scale, height: imagePixelSize.height * scale)
    }

    private func displayPointToImagePixel(_ point: CGPoint) -> CGPoint {
        guard displaySize.width > 0, displaySize.height > 0 else { return .zero }
        let scaleX = imagePixelSize.width / displaySize.width
        let scaleY = imagePixelSize.height / displaySize.height
        return CGPoint(x: point.x * scaleX, y: point.y * scaleY)
    }

    private func imagePixelToDisplayPoint(_ point: CGPoint) -> CGPoint {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0 else { return .zero }
        let scaleX = displaySize.width / imagePixelSize.width
        let scaleY = displaySize.height / imagePixelSize.height
        return CGPoint(x: point.x * scaleX, y: point.y * scaleY)
    }

    private func clampToBounds(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }
}

private struct PinMarkerView: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(.white)
                .frame(width: 20, height: 20)
            Image(systemName: "mappin.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(FAColor.accentOrange)
        }
        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
    }
}
