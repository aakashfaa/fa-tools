//
//  LineItemCaptureView.swift
//  FA Tools
//
//  Per-item capture screen: title, the two photo slots (location, description
//  - each can hold multiple photos), location detail, and description, each
//  with optional on-device dictation. Everything saves to SwiftData immediately.
//

import SwiftData
import SwiftUI

struct LineItemCaptureView: View {
    @Bindable var item: FieldReportItem

    @Environment(\.modelContext) private var modelContext
    @State private var showingCamera = false
    @State private var activeSlot: PhotoSlot = .location
    @State private var pinPlacementPhoto: FieldReportItemPhoto?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                titleCard
                openItemToggleCard
                photoSlotSection(title: "Location Photo(s)", slot: .location)
                locationDetailCard
                photoSlotSection(title: "Description / Detail Photo(s)", slot: .description)
                descriptionCard
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(item.title.isEmpty ? "New Item" : item.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { LocationWeatherService.shared.requestLocation() }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraCaptureView { images in
                addPhotos(images, to: activeSlot)
            }
        }
        .navigationDestination(item: $pinPlacementPhoto) { photo in
            if let project = item.report?.project {
                FloorPlanPinPlacementView(photo: photo, project: project)
            } else {
                EmptyView()
            }
        }
    }

    private var titleCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TITLE (OPTIONAL)").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                    Spacer()
                    DictationButton(text: Binding(
                        get: { item.title },
                        set: { item.title = $0; touch() }
                    ))
                }
                TextField("e.g. Roof Flashing Detail", text: Binding(
                    get: { item.title },
                    set: { item.title = $0; touch() }
                ))
                .font(FATextStyle.bodyBold)
            }
        }
    }

    private var openItemToggleCard: some View {
        FACard {
            Toggle(isOn: Binding(
                get: { item.status == .open },
                set: { isOn in item.status = isOn ? .open : nil; touch() }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Flag for Follow-Up").font(FATextStyle.bodyBold).foregroundStyle(FAColor.navy)
                    Text("Carries forward as an open item on future reports until resolved.")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
            }
            .tint(FAColor.accentOrange)
        }
    }

    private var locationDetailCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                Text("LOCATION / DIRECTION / DETAIL").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                TextField("e.g. North stair, Level 3, facing east", text: Binding(
                    get: { item.locationDetail ?? "" },
                    set: { item.locationDetail = $0.isEmpty ? nil : $0; touch() }
                ))
                .font(FATextStyle.body)
            }
        }
    }

    private var descriptionCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("DESCRIPTION").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                    Spacer()
                    DictationButton(text: Binding(
                        get: { item.itemDescription ?? "" },
                        set: { item.itemDescription = $0.isEmpty ? nil : $0; touch() }
                    ))
                }
                TextEditor(text: Binding(
                    get: { item.itemDescription ?? "" },
                    set: { item.itemDescription = $0.isEmpty ? nil : $0; touch() }
                ))
                .frame(minHeight: 90)
                .font(FATextStyle.body)
            }
        }
    }

    private func photoSlotSection(title: String, slot: PhotoSlot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            PhotoSlotStrip(
                photos: item.photos(in: slot),
                onAdd: {
                    activeSlot = slot
                    showingCamera = true
                },
                onDelete: { photo in deletePhoto(photo) },
                onPlacePin: item.report?.project != nil ? { photo in pinPlacementPhoto = photo } : nil
            )
        }
    }

    private func addPhotos(_ images: [UIImage], to slot: PhotoSlot) {
        guard !images.isEmpty else { return }
        let location = LocationWeatherService.shared.lastLocation
        var nextOrder = (item.photos(in: slot).map(\.sortOrder).max() ?? -1) + 1
        for image in images {
            guard let fileName = try? PhotoStorageService.save(image: image) else { continue }
            let photo = FieldReportItemPhoto(
                item: item,
                slot: slot,
                sortOrder: nextOrder,
                localFileName: fileName,
                gpsLat: location?.coordinate.latitude,
                gpsLng: location?.coordinate.longitude,
                createdByUserID: AuthService.shared.currentUserID ?? UUID()
            )
            modelContext.insert(photo)
            nextOrder += 1
        }
        touch()
    }

    private func deletePhoto(_ photo: FieldReportItemPhoto) {
        if let fileName = photo.localFileName {
            PhotoStorageService.delete(fileName: fileName)
        }
        modelContext.delete(photo)
        touch()
    }

    private func touch() {
        item.updatedAt = .now
        if item.syncStatus == .synced { item.syncStatus = .pending }
        try? modelContext.save()
        SyncService.shared.triggerSync()
    }
}
