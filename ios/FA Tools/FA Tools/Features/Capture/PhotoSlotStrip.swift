//
//  PhotoSlotStrip.swift
//  FA Tools
//
//  Horizontal thumbnail strip for one photo slot (location or description),
//  supporting multiple photos per slot per the product decision.
//
//  The add tile's icon/label are caller-supplied because the two slots are
//  filled in genuinely different ways: the description slot opens the camera,
//  while the location slot opens floor plan pin placement (which renders its own
//  image - see FloorPlanPinPlacementView). A camera glyph on the location slot
//  would promise a viewfinder that never appears.
//

import SwiftUI

struct PhotoSlotStrip: View {
    let photos: [FieldReportItemPhoto]
    let onAdd: () -> Void
    let onDelete: (FieldReportItemPhoto) -> Void
    var addSystemImage: String = "camera.fill"
    var addLabel: String = "Add"
    /// When set, the add tile opens this menu instead of calling `onAdd`
    /// (description slot: camera / library / My Photos). Location slot leaves it nil.
    var addMenu: AnyView? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(photos) { photo in
                    PhotoThumbnail(photo: photo, onDelete: { onDelete(photo) })
                }
                if let addMenu {
                    Menu { addMenu } label: { addTile }
                } else {
                    Button(action: onAdd) { addTile }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

extension PhotoSlotStrip {
    fileprivate var addTile: some View {
        VStack(spacing: 4) {
            Image(systemName: addSystemImage)
            Text(addLabel).font(FATextStyle.caption)
        }
        .foregroundStyle(FAColor.accentOrange)
        .frame(width: 84, height: 84)
        .background(FAColor.nearWhiteFill)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(FAColor.dashedBorderGray, style: StrokeStyle(lineWidth: 1.5, dash: [5]))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct PhotoThumbnail: View {
    let photo: FieldReportItemPhoto
    let onDelete: () -> Void
    @State private var image: UIImage?
    @State private var confirmingDelete = false
    @State private var saveMessage: String?

    var body: some View {
        Group {
            if let image {
                // Fit, not fill: the exported .docx sizes every photo by its own
                // aspect ratio (DocxImage.inlineDrawing), so a thumbnail that
                // slices a 4:3 shot into a square is the app disagreeing with
                // its own deliverable. The fill behind the frame keeps the
                // letterboxed edges reading as a mat rather than a glitch.
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(FAColor.lightGrayFill)
                    .overlay(Image(systemName: "photo").foregroundStyle(FAColor.midGray))
            }
        }
        .frame(width: 84, height: 84)
        .background(FAColor.lightGrayFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            // One stray tap used to destroy the photo; ask first.
            Button { confirmingDelete = true } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .offset(x: 6, y: -6)
        }
        // A pinned photo is marked, not re-pinnable: the pin is now what created
        // the image (FloorPlanPinPlacementView), so "move the pin" would mean
        // re-rendering a different picture. Deleting and placing a new pin is the
        // honest edit, and it's one extra tap.
        .overlay(alignment: .bottomTrailing) {
            if photo.floorX != nil {
                Image(systemName: "mappin.circle.fill")
                    .foregroundStyle(.white, FAColor.accentOrange)
                    .offset(x: 6, y: 6)
            }
        }
        .contextMenu {
            if image != nil {
                Button {
                    Task {
                        // The tile only holds a downsampled thumbnail; save
                        // the full-resolution photo.
                        guard let full = await PhotoImageLoader.fullImage(for: photo) else {
                            saveMessage = "Couldn't load this photo. Check your connection and try again."
                            return
                        }
                        let ok = await PhotoLibrarySaver.save(full)
                        saveMessage = ok ? "Saved to Photos" : PhotoLibrarySaver.failureMessage()
                    }
                } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
            }
        }
        .alert("Delete Photo?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Photos taken in FA Tools stay in My Photos (account menu) for \(PhotoArchiveService.retentionDays) days.")
        }
        .alert(saveMessage ?? "", isPresented: Binding(get: { saveMessage != nil }, set: { if !$0 { saveMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
        // Local file if this device still has it, else the Storage copy - a
        // collaborator's photo (or our own after the local file was purged)
        // has no local file at all and used to render as an empty tile.
        // Keyed on storagePath so a photo that finishes uploading after its
        // local file vanished still gets a second chance.
        .task(id: photo.storagePath) {
            image = await PhotoImageLoader.thumbnail(for: photo, maxPixel: 300)
        }
    }
}
