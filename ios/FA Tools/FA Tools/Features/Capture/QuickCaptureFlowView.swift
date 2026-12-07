//
//  QuickCaptureFlowView.swift
//  FA Tools
//
//  Camera-first "quick add" entry point wired to a report detail section's
//  "Take Photos" menu action. This view has no UI of its own beyond the
//  camera: it immediately presents CameraCaptureView full-screen, and once
//  that flow finishes it creates the new FieldReportItem (photos saved into
//  the .description slot, mirroring LineItemCaptureView.addPhotos) and dismisses
//  itself back to the report detail page. The item stays fully editable
//  afterward via the existing LineItemCaptureView. If the user backs out of
//  the camera with zero photos taken, nothing is created.
//
//  When the captured floor has a calibrated plan, the camera also returns an
//  auto-generated map snippet (a zoomed crop with a dot at the current GPS fix)
//  which lands in the item's .location slot - so a normal capture produces both
//  the real site photos and a "where this is" reference with no extra steps.
//  That happens unconditionally: the report-level `includeLocationPhotos`
//  preference the camera's switch edits controls whether the reference is
//  *printed* (FieldReportItem.showsLocationColumn), never whether it is
//  recorded, so turning the printout off can't lose the record.
//

import CoreLocation
import SwiftData
import SwiftUI

struct QuickCaptureFlowView: View {
    let report: FieldReport
    let levelName: String?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var showingCamera = true
    @State private var didFinish = false

    /// The calibrated plan for the floor being captured, if any. Nil - and so no
    /// location-snippet UI at all in the camera - for an unlevelled capture, a
    /// project with no plan for this floor, or a plan that was uploaded but never
    /// aligned (the same "calibrated only" rule FloorPlanPinPlacementView applies).
    private var calibratedFloorPlan: ProjectFloorPlan? {
        guard let levelName else { return nil }
        return report.project?.floorPlans.first { $0.levelName == levelName && $0.isCalibrated }
    }

    var body: some View {
        Color.clear
            .fullScreenCover(isPresented: $showingCamera) {
                CameraCaptureView(
                    floorPlan: calibratedFloorPlan,
                    // Bound through, not seeded: the in-camera switch is the same
                    // report-level display preference the report detail screen
                    // shows, so the two can never drift apart.
                    showLocationReferenceInReport: Binding(
                        get: { report.includeLocationPhotos },
                        set: { newValue in
                            guard report.includeLocationPhotos != newValue else { return }
                            report.includeLocationPhotos = newValue
                            report.updatedAt = .now
                            if report.syncStatus == .synced { report.syncStatus = .pending }
                            try? modelContext.save()
                            SyncService.shared.triggerSync()
                        }
                    )
                ) { result in
                    didFinish = true
                    handleResult(result)
                }
            }
            .onChange(of: showingCamera) { _, isShowing in
                guard !isShowing, !didFinish else { return }
                // The camera's own close button was tapped with nothing
                // captured - nothing to create, just dismiss this wrapper.
                dismiss()
            }
    }

    private func handleResult(_ result: CaptureResult) {
        guard !result.images.isEmpty else {
            dismiss()
            return
        }

        PhotoArchiveService.recordCameraCapture(result.images)

        let nextSequence = (report.items.map(\.localSequenceNumber).max() ?? 0) + 1
        let newItem = FieldReportItem(
            report: report,
            localSequenceNumber: nextSequence,
            levelName: levelName,
            itemDescription: result.transcript.isEmpty ? nil : result.transcript,
            sortOrder: (report.items.map(\.sortOrder).max() ?? -1) + 1,
            createdByUserID: AuthService.shared.currentUserID ?? UUID()
        )
        modelContext.insert(newItem)

        // Mirrors LineItemCaptureView.addPhotos exactly, minus the slot
        // picker - quick-capture always lands photos in .description.
        let location = LocationWeatherService.shared.lastLocation
        var nextOrder = 0
        for image in result.images {
            guard let fileName = try? PhotoStorageService.save(image: image) else { continue }
            let photo = FieldReportItemPhoto(
                item: newItem,
                slot: .description,
                sortOrder: nextOrder,
                localFileName: fileName,
                gpsLat: location?.coordinate.latitude,
                gpsLng: location?.coordinate.longitude,
                createdByUserID: AuthService.shared.currentUserID ?? UUID()
            )
            modelContext.insert(photo)
            nextOrder += 1
        }

        // The auto-generated map snippet, whenever a render succeeded - i.e. the
        // floor had a calibrated plan and there was a fix. Not conditioned on the
        // display preference: that only decides whether it prints. Same save path
        // and same GPS tagging as the real photos above - it is a normal
        // .location slot photo from here on, fully deletable in
        // LineItemCaptureView and replaceable by placing a pin.
        if let snippet = result.locationSnippet,
           let fileName = try? PhotoStorageService.save(image: snippet) {
            let photo = FieldReportItemPhoto(
                item: newItem,
                slot: .location,
                sortOrder: 0,
                localFileName: fileName,
                gpsLat: location?.coordinate.latitude,
                gpsLng: location?.coordinate.longitude,
                createdByUserID: AuthService.shared.currentUserID ?? UUID()
            )
            modelContext.insert(photo)
        }

        try? modelContext.save()
        SyncService.shared.triggerSync()
        dismiss()
    }
}
