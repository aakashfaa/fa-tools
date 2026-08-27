//
//  LineItemCaptureView.swift
//  FA Tools
//
//  Per-item capture screen: title, the two photo slots (location, description
//  - each can hold multiple photos), location detail, and description, each
//  with optional on-device dictation. Everything saves to SwiftData immediately.
//
//  The two slots are filled in different ways on purpose. Description photos are
//  camera shots. A location reference is not photographed at all: it is a map
//  snippet generated from a pin the user places on the floor's calibrated plan
//  (FloorPlanPinPlacementView), which is the only way to add one here - so the
//  slot can't fill up with hand-held shots of a plan taped to a wall, and every
//  pinned reference carries the floorLevel/floorX/floorY the pin was placed at
//  needs. Placing a pin replaces whatever reference the item already had rather
//  than adding a second one. With no calibrated plan for the item's floor there
//  is nothing to pin and deliberately no camera fallback, so the button leads to
//  floor plan setup instead.
//

import CoreLocation
import SwiftData
import SwiftUI

/// One suggestion pill above the description field. `label` is what's shown
/// (possibly truncated); `fullText` is always what gets inserted.
private struct DescriptionSuggestion: Identifiable {
    var id: String { fullText }
    let label: String
    let fullText: String
}

struct LineItemCaptureView: View {
    @Bindable var item: FieldReportItem

    @Environment(\.modelContext) private var modelContext
    @State private var showingCamera = false
    @State private var pinPlacementProject: Project?
    @State private var showingFloorPlanSetup = false
    /// Mirrors the title/description DictationButtons' active state, so the
    /// text field each is bound to can be disabled while dictation is live -
    /// otherwise typing during dictation gets wiped by the next partial
    /// result (DictationButton.apply(_:) replaces the whole field).
    @State private var isDictatingTitle = false
    @State private var isDictatingDescription = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                titleCard
                openItemToggleCard
                locationReferenceSection
                locationDetailCard
                descriptionPhotoSection
                descriptionCard
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(item.title.isEmpty ? "New Item" : item.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { LocationWeatherService.shared.requestLocation() }
        .fullScreenCover(isPresented: $showingCamera) {
            // Description photos only - the location slot has no camera path.
            CameraCaptureView { result in
                addPhotos(result.images, to: .description)
                // A voice note dictated inside the camera has to land somewhere,
                // otherwise recording one and tapping "Use N Photos" silently
                // throws it away. It appends to the item's description, the same
                // field this screen's own dictation button writes to.
                appendToDescription(result.transcript)
            }
        }
        .navigationDestination(item: $pinPlacementProject) { project in
            FloorPlanPinPlacementView(item: item, project: project)
        }
        .sheet(isPresented: $showingFloorPlanSetup) {
            NavigationStack {
                if let project = item.report?.project {
                    FloorPlanManagementView(project: project)
                }
            }
        }
    }

    private var titleCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TITLE (OPTIONAL)").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                    Spacer()
                    DictationButton(
                        text: Binding(
                            get: { item.title },
                            set: { item.title = $0; touch() }
                        ),
                        isDictating: $isDictatingTitle
                    )
                }
                TextField("e.g. Roof Flashing Detail", text: Binding(
                    get: { item.title },
                    set: { item.title = $0; touch() }
                ))
                .font(FATextStyle.bodyBold)
                .disabled(isDictatingTitle)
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
                    DictationButton(
                        text: Binding(
                            get: { item.itemDescription ?? "" },
                            set: { item.itemDescription = $0.isEmpty ? nil : $0; touch() }
                        ),
                        isDictating: $isDictatingDescription
                    )
                }
                descriptionSuggestionPills
                TextEditor(text: Binding(
                    get: { item.itemDescription ?? "" },
                    set: { item.itemDescription = $0.isEmpty ? nil : $0; touch() }
                ))
                .frame(minHeight: 90)
                .font(FATextStyle.body)
                .disabled(isDictatingDescription)
            }
        }
    }

    /// One-tap descriptions for text inspectors type over and over. Always
    /// offers the two fixed pills; appends a third sourced from a previous
    /// report's item on the same floor when one exists (see
    /// `FieldReportItem.previousDescriptionSuggestion`), skipping it if it
    /// duplicates a fixed pill. Tapping a pill appends via `appendToDescription`
    /// rather than replacing, same as dictation from the camera sheet.
    ///
    /// Kept as its own subview (not inlined into `descriptionCard`'s VStack)
    /// so the type checker isn't asked to solve one giant expression - this
    /// file has hit "compiler unable to type-check in reasonable time" before.
    private var descriptionSuggestionPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(descriptionSuggestions) { suggestion in
                    Button {
                        appendToDescription(suggestion.fullText)
                    } label: {
                        Text(suggestion.label)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.navy)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(FAColor.lightGrayFill)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .disabled(isDictatingDescription)
    }

    private var descriptionSuggestions: [DescriptionSuggestion] {
        var suggestions = [
            DescriptionSuggestion(label: "All OK", fullText: "All OK"),
            DescriptionSuggestion(label: "Needs escalation", fullText: "Needs escalation"),
        ]
        if let previous = item.previousDescriptionSuggestion,
           !suggestions.contains(where: { $0.fullText == previous }) {
            suggestions.append(DescriptionSuggestion(label: Self.truncatedPillLabel(previous), fullText: previous))
        }
        return suggestions
    }

    /// Truncates a previous-report description for pill display only - the
    /// text inserted via `appendToDescription` is always the untruncated
    /// `fullText`.
    private static func truncatedPillLabel(_ text: String, limit: Int = 40) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\u{2026}"
    }

    /// Pin placement, not the camera: see the file header. Tapping "Place Pin"
    /// goes straight to the plan when the item's floor has a calibrated one, and
    /// straight to floor plan setup when it doesn't - the same destination
    /// FloorPlanPinPlacementView's own empty state offers, reached one screen
    /// earlier since there is no pin to place yet either way.
    private var locationReferenceSection: some View {
        photoSlotSection(
            title: "Location Reference",
            slot: .location,
            addSystemImage: "mappin.and.ellipse",
            addLabel: "Place Pin"
        ) {
            guard let project = item.report?.project else { return }
            if item.calibratedFloorPlan != nil {
                pinPlacementProject = project
            } else {
                showingFloorPlanSetup = true
            }
        }
    }

    private var descriptionPhotoSection: some View {
        photoSlotSection(title: "Description / Detail Photo(s)", slot: .description) {
            showingCamera = true
        }
    }

    private func photoSlotSection(
        title: String,
        slot: PhotoSlot,
        addSystemImage: String = "camera.fill",
        addLabel: String = "Add",
        onAdd: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            PhotoSlotStrip(
                photos: item.photos(in: slot),
                onAdd: onAdd,
                onDelete: { photo in deletePhoto(photo) },
                addSystemImage: addSystemImage,
                addLabel: addLabel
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

    /// Appends a transcript dictated in the camera to the item's description.
    private func appendToDescription(_ transcript: String) {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = item.itemDescription ?? ""
        item.itemDescription = existing.isEmpty ? trimmed : "\(existing)\n\(trimmed)"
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
