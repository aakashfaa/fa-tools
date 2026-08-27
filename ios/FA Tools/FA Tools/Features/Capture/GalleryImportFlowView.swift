//
//  GalleryImportFlowView.swift
//  FA Tools
//
//  Photo-library counterpart to QuickCaptureFlowView, wired to a report detail
//  section's "Import from Gallery" menu action. This view has no UI of its own
//  beyond the system PhotosPicker: it immediately presents it, and once the
//  user finishes selecting it loads the chosen images, creates the new
//  FieldReportItem (photos saved into the .description slot, mirroring
//  QuickCaptureFlowView.handleResult and LineItemCaptureView.addPhotos), and
//  dismisses itself back to the report detail page. The item stays fully
//  editable afterward via the existing LineItemCaptureView. If the user
//  cancels the picker, or picks nothing, nothing is created.
//
//  Unlike quick-capture, imported photos are not tagged with the device's
//  current GPS fix - see the comment at the photo-creation loop below.
//

import PhotosUI
import SwiftData
import SwiftUI

struct GalleryImportFlowView: View {
    let report: FieldReport
    let levelName: String?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var showingPicker = true
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var isLoading = false
    @State private var didFinish = false

    var body: some View {
        Color.clear
            .photosPicker(isPresented: $showingPicker, selection: $selectedItems, matching: .images)
            .onChange(of: selectedItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                didFinish = true
                Task { await loadAndCreateItem(from: newItems) }
            }
            .onChange(of: showingPicker) { _, isShowing in
                guard !isShowing, !didFinish else { return }
                // The picker's own cancel was tapped with nothing selected -
                // nothing to create, just dismiss this wrapper.
                dismiss()
            }
            .overlay {
                if isLoading {
                    ProgressView("Importing photos\u{2026}")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .disabled(isLoading)
    }

    /// Loads every selected item's image data in selection order, then hands
    /// off to the same creation path CameraCaptureView's result goes through.
    private func loadAndCreateItem(from items: [PhotosPickerItem]) async {
        isLoading = true
        var images: [UIImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else { continue }
            images.append(image)
        }
        isLoading = false
        createItem(with: images)
    }

    private func createItem(with images: [UIImage]) {
        guard !images.isEmpty else {
            dismiss()
            return
        }

        let nextSequence = (report.items.map(\.localSequenceNumber).max() ?? 0) + 1
        let newItem = FieldReportItem(
            report: report,
            localSequenceNumber: nextSequence,
            levelName: levelName,
            itemDescription: nil,
            sortOrder: (report.items.map(\.sortOrder).max() ?? -1) + 1,
            createdByUserID: AuthService.shared.currentUserID ?? UUID()
        )
        modelContext.insert(newItem)

        // Mirrors QuickCaptureFlowView.handleResult, minus GPS tagging: these
        // photos may have been taken anywhere, days or years before this
        // import, so stamping them with the device's *current* location would
        // be actively misleading rather than merely absent.
        var nextOrder = 0
        for image in images {
            guard let fileName = try? PhotoStorageService.save(image: image) else { continue }
            let photo = FieldReportItemPhoto(
                item: newItem,
                slot: .description,
                sortOrder: nextOrder,
                localFileName: fileName,
                gpsLat: nil,
                gpsLng: nil,
                createdByUserID: AuthService.shared.currentUserID ?? UUID()
            )
            modelContext.insert(photo)
            nextOrder += 1
        }

        try? modelContext.save()
        SyncService.shared.triggerSync()
        dismiss()
    }
}
