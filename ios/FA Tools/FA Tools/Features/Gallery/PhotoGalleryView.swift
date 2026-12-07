//
//  PhotoGalleryView.swift
//  FA Tools
//
//  "My Photos": the signed-in user's in-app camera shots (PhotoArchiveService),
//  newest first, grouped by day. Browse mode lets them view/save/share/delete;
//  pick mode returns the selected photos to a caller (e.g. adding to an item).
//

import SwiftUI

struct PhotoGalleryView: View {
    enum Mode {
        case browse
        case pick(onPick: ([UIImage]) -> Void)
    }

    var mode: Mode = .browse

    @Environment(\.dismiss) private var dismiss
    @State private var photos: [ArchivedPhoto] = []
    @State private var selection: Set<String> = []
    @State private var viewing: ArchivedPhoto?

    private var isPicking: Bool {
        if case .pick = mode { return true }
        return false
    }

    private var groups: [(day: Date, photos: [ArchivedPhoto])] {
        let byDay = Dictionary(grouping: photos) { Calendar.current.startOfDay(for: $0.date) }
        return byDay.keys.sorted(by: >).map { ($0, byDay[$0] ?? []) }
    }

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 4)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if photos.isEmpty {
                    Text("No photos yet.")
                        .font(FATextStyle.body)
                        .foregroundStyle(FAColor.midGray)
                        .padding(.top, 60)
                } else {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(groups, id: \.day) { group in
                            Text(group.day.formatted(date: .complete, time: .omitted))
                                .font(FATextStyle.label)
                                .foregroundStyle(FAColor.midGray)
                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(group.photos) { photo in
                                    GalleryCell(photo: photo, isSelected: selection.contains(photo.id), isPicking: isPicking)
                                        .onTapGesture { tapped(photo) }
                                }
                            }
                        }
                    }
                    .padding(12)
                }
                Text("Photos you take in FA Tools are kept here for \(PhotoArchiveService.retentionDays) days.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
                    .multilineTextAlignment(.center)
                    .padding(20)
            }
            .navigationTitle(isPicking ? "Choose Photos" : "My Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isPicking ? "Cancel" : "Done") { dismiss() }
                }
                if case .pick(let onPick) = mode {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add\(selection.isEmpty ? "" : " (\(selection.count))")") {
                            let images = photos.filter { selection.contains($0.id) }
                                .reversed() // oldest first, so they land in capture order
                                .compactMap { UIImage(contentsOfFile: $0.url.path) }
                            onPick(Array(images))
                            dismiss()
                        }
                        .disabled(selection.isEmpty)
                    }
                }
            }
            .fullScreenCover(item: $viewing) { photo in
                GalleryViewer(photo: photo) {
                    PhotoArchiveService.delete(photo)
                    reload()
                }
            }
            .task { reload() }
        }
    }

    private func tapped(_ photo: ArchivedPhoto) {
        if isPicking {
            if selection.contains(photo.id) { selection.remove(photo.id) } else { selection.insert(photo.id) }
        } else {
            viewing = photo
        }
    }

    private func reload() {
        guard let userID = AuthService.shared.currentUserID else { photos = []; return }
        PhotoArchiveService.pruneExpired(for: userID)
        photos = PhotoArchiveService.photos(for: userID)
    }
}

private struct GalleryCell: View {
    let photo: ArchivedPhoto
    let isSelected: Bool
    let isPicking: Bool
    @State private var image: UIImage?

    var body: some View {
        Color(FAColor.lightGrayFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .overlay(alignment: .topTrailing) {
                if isPicking {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.white, isSelected ? FAColor.accentOrange : .black.opacity(0.4))
                        .padding(6)
                }
            }
            .contentShape(Rectangle())
            .task {
                let url = photo.url
                image = await Task.detached { PhotoArchiveService.thumbnail(for: url, maxPixel: 300) }.value
            }
    }
}

private struct GalleryViewer: View {
    let photo: ArchivedPhoto
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var confirmingDelete = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(photo.date.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        guard let image else { return }
                        Task {
                            let ok = await PhotoLibrarySaver.save(image)
                            message = ok ? "Saved to Photos" : PhotoLibrarySaver.failureMessage()
                        }
                    } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                    Spacer()
                    ShareLink(item: photo.url) { Label("Share", systemImage: "square.and.arrow.up") }
                    Spacer()
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .alert("Delete Photo?", isPresented: $confirmingDelete) {
                Button("Delete", role: .destructive) { onDelete(); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently removes it from My Photos.")
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .task {
                let url = photo.url
                image = await Task.detached { PhotoArchiveService.thumbnail(for: url, maxPixel: 2400) }.value
            }
        }
    }
}
