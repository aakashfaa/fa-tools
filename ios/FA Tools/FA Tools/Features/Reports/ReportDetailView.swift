//
//  ReportDetailView.swift
//  FA Tools
//
//  Hub screen for a single field report: metadata, general notes, per-floor
//  line item sections, the "Unclosed Items" review surface (absorbs the old
//  OpenItemsImportView), and the entry point to preview/export. Everything
//  here reads/writes SwiftData directly and works fully offline.
//

import SwiftData
import SwiftUI

/// Identifies one collapsible line-item section on the report detail page.
/// `.level` sections come from the project's current floor list; `.unassigned`
/// catches items tagged with a floor name that no longer exists (renamed or
/// deleted in Settings) so they never silently disappear; `.unclosed` is the
/// intentional "no specific floor" bucket, and also hosts the carried-forward
/// open-items review cards.
private enum ItemSectionKey: Hashable {
    case level(String)
    case unassigned
    case unclosed
}

extension ItemSectionKey: Identifiable {
    var id: Self { self }
}

/// One item's ordering as it stood *before* a drag, so Cancel can put the whole
/// report back exactly the way it was. `levelName` rides along because a
/// cross-section drop rewrites it too.
private struct ItemOrderSnapshot {
    let item: FieldReportItem
    let sortOrder: Int
    let levelName: String?
}

/// Captured before a drag mutates anything: the ordering to fall back to, plus
/// every item's printed label as it read at that moment. Both halves have to be
/// taken up front - printed numbers are positional now, so after the move there
/// is no way to work out what they used to be.
private struct ReorderAudit {
    let snapshots: [ItemOrderSnapshot]
    let labels: [UUID: String]
}

/// One item whose printed number moved.
private struct LabelChange: Identifiable {
    var id: String { oldLabel }
    let oldLabel: String
    let newLabel: String
    let title: String
}

/// A completed reorder that changed the number of at least one item a later
/// report explicitly cites - held until the user confirms or backs out.
private struct RenumberWarning: Identifiable {
    let id = UUID()
    let changes: [LabelChange]
    let citingReportNumbers: [String]
    let mentions: [ItemReferenceAuditService.StaleNumberMention]
    /// Every old -> new label pair from this reorder, applied together in one
    /// pass so a shift-by-one can't rewrite the same mention twice.
    let replacements: [String: String]
    let audit: ReorderAudit

    var mentionCount: Int {
        mentions.reduce(0) { $0 + $1.occurrences }
    }
}

struct ReportDetailView: View {
    @Bindable var report: FieldReport

    @Environment(\.modelContext) private var modelContext
    /// Popping back to the reports list after the report is deleted - this view
    /// is pushed from ReportsListView, so a plain dismiss is the whole story.
    @Environment(\.dismiss) private var dismiss
    @State private var collapsedSections: Set<ItemSectionKey> = []
    @State private var quickCaptureTarget: ItemSectionKey?   // later phase: opens camera-first capture for this section
    @State private var galleryImportTarget: ItemSectionKey?   // opens photo-library import for this section
    @State private var importTarget: ItemSectionKey?          // later phase: opens "import from previous report" for this section
    @State private var showingPreview = false

    // MARK: Report-number editor
    /// Driven by the tappable navigation title. The draft is free-form text: it
    /// is stored verbatim as `report.displayNumberOverride`, so "ABC007" is as
    /// valid as "12" and blank means "no override".
    @State private var showingNumberEditor = false
    @State private var numberDraft = ""

    /// Guards the (destructive, irreversible) whole-report delete.
    @State private var showingDeleteConfirmation = false

    // MARK: Drag-and-drop state
    /// Section currently under the pointer during a drag - drives the header
    /// highlight so a collapsed section still reads as a live drop target.
    @State private var dropTargetSection: ItemSectionKey?
    /// Row currently under the pointer - draws the orange insertion bar.
    @State private var dropTargetItemID: UUID?
    /// Item that just landed in a different section; briefly outlined in orange
    /// so the move is obvious even if the destination scrolled into view late.
    @State private var recentlyMovedItemID: UUID?
    @State private var reorderFeedback = 0
    @State private var crossSectionFeedback = 0
    /// Set by a drag that renumbered an item cited by a later report; drives the
    /// confirmation sheet, which is the only way back out of the move.
    @State private var renumberWarning: RenumberWarning?

    // MARK: Item delete state
    /// Row whose swipe-to-delete button is currently revealed (one at a time).
    @State private var swipeOpenItemID: UUID?
    /// Item awaiting the "Delete Item N?" confirmation.
    @State private var itemPendingDelete: FieldReportItem?

    /// Mirrors the general-notes DictationButton's active state, so the notes
    /// editor can be disabled while dictation is live - otherwise typing during
    /// dictation gets wiped by the next partial result (DictationButton's
    /// apply(_:) replaces the whole field).
    @State private var isDictatingNotes = false

    /// Deleted underneath this screen - e.g. a sync pass removing a project
    /// this account lost access to, or a report/item deleted on another
    /// device, while it was open. Reading properties of a deleted SwiftData
    /// model can trap, so nothing touches `report` once this is true (same
    /// guard as LineItemCaptureView.isGone).
    private var isGone: Bool {
        report.isDeleted || report.modelContext == nil
    }

    var body: some View {
        if isGone {
            Color.clear
        } else {
            content
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                metadataCard
                locationReferenceCard
                floorReferenceCard
                generalNotesCard

                ForEach(report.project?.levels ?? [], id: \.self) { level in
                    section(.level(level), title: level)
                }

                if !items(for: .unassigned).isEmpty {
                    section(.unassigned, title: "Unassigned")
                }

                section(.unclosed, title: "Unclosed Items")

                Button {
                    showingPreview = true
                } label: {
                    Label("Preview & Export", systemImage: "doc.richtext")
                }
                .buttonStyle(FAPrimaryButtonStyle())
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        // The plain title stays for the parent screen's back-button label; the
        // .principal item replaces what's actually drawn with a tappable version
        // of the same text, which is the "click the number at the top" affordance.
        .navigationTitle("Report \(report.displayNumber)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    beginEditingReportNumber()
                } label: {
                    HStack(spacing: 5) {
                        Text("Report \(report.displayNumber)")
                            .font(FATextStyle.cardTitle)
                            .foregroundStyle(titleTint)
                        Image(systemName: report.syncStatus == .failed ? "exclamationmark.triangle.fill" : "pencil")
                            .font(FATextStyle.caption)
                            .foregroundStyle(report.syncStatus == .failed ? FAColor.destructive : FAColor.midGray)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Report number \(report.displayNumber), tap to edit")
            }
            // Sits on its own in the trailing slot rather than inside a menu:
            // one tap can't destroy anything (the alert below always confirms
            // first), and hiding the only way to delete a report behind an
            // ellipsis made it hard to find in testing.
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                }
                .foregroundStyle(FAColor.destructive)
                .accessibilityLabel("Delete report")
            }
        }
        .alert("Delete This Report?", isPresented: $showingDeleteConfirmation) {
            Button("Delete Report", role: .destructive) { deleteReport() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the report and all of its line items and photos. This can't be undone.")
        }
        .alert(
            "Delete Item \(itemPendingDelete.map { $0.displayNumber(reportDisplayNumber: report.displayNumber) } ?? "")?",
            isPresented: Binding(
                get: { itemPendingDelete != nil },
                set: { if !$0 { itemPendingDelete = nil } }
            ),
            presenting: itemPendingDelete
        ) { item in
            Button("Delete Item", role: .destructive) { confirmDelete(item) }
            Button("Cancel", role: .cancel) { swipeOpenItemID = nil }
        } message: { _ in
            Text("This deletes the item and its photos. Later items will be renumbered. This can't be undone.")
        }
        .sheet(isPresented: $showingPreview) {
            ReportPreviewView(report: report)
        }
        .sheet(isPresented: $showingNumberEditor) {
            reportNumberEditor
        }
        .fullScreenCover(item: $quickCaptureTarget) { key in
            QuickCaptureFlowView(report: report, levelName: levelName(for: key))
        }
        .sheet(item: $galleryImportTarget) { key in
            GalleryImportFlowView(report: report, levelName: levelName(for: key))
        }
        .sheet(item: $importTarget) { _ in
            ImportPreviousItemsView(report: report)
        }
        .sheet(item: $renumberWarning) { warning in
            RenumberWarningSheet(
                changes: warning.changes,
                citingReportNumbers: warning.citingReportNumbers,
                mentionCount: warning.mentionCount,
                onCancel: { cancelRenumber(warning) },
                onKeep: { keepRenumber(warning, updatingTextMentions: false) },
                onKeepAndUpdate: { keepRenumber(warning, updatingTextMentions: true) }
            )
        }
        .sensoryFeedback(.impact(weight: .light), trigger: reorderFeedback)
        .sensoryFeedback(.success, trigger: crossSectionFeedback)
    }

    // MARK: - Report number

    /// A failed sync is the only thing that can go wrong with this report's
    /// number, and nothing else on this screen surfaced sync failures - so the
    /// title itself carries the warning rather than a whole new status UI.
    private var titleTint: Color {
        report.syncStatus == .failed ? FAColor.destructive : FAColor.navy
    }

    private func beginEditingReportNumber() {
        numberDraft = report.displayNumberOverride ?? ""
        showingNumberEditor = true
    }

    /// The draft exactly as it will be stored: trimmed, and nil when blank -
    /// which is what "fall back to this project's automatic numbering" means to
    /// `FieldReport.displayNumber`.
    private var draftOverride: String? {
        let trimmed = numberDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What this report would print with the override cleared. Mirrors the
    /// non-override half of `FieldReport.displayNumber` - kept in step with it
    /// by hand so the preview can show the automatic value while an override is
    /// still set on the model.
    private var automaticDisplayNumber: String {
        guard let reportNumber = report.reportNumber else {
            return "DRAFT-\(report.localSequenceNumber)"
        }
        let prefix = report.project?.reportNumberPrefix ?? "F"
        return "\(prefix)\(String(format: "%03d", reportNumber))"
    }

    /// The exact string the report - and, with "-01", "-02"... appended, every
    /// one of its line items - will print if the draft is saved.
    private var draftPreview: String {
        draftOverride ?? automaticDisplayNumber
    }

    private var reportNumberEditor: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("REPORT NUMBER")
                    .font(FATextStyle.label)
                    .foregroundStyle(FAColor.midGray)
                // Free text, not a number: report numbers are codes ("ABC007"),
                // so autocorrect is off and typing is capitalized to match how
                // they're written on paper.
                TextField("e.g. ABC007", text: $numberDraft)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .faaFieldStyle()
                Text("Prints as \(draftPreview), with line items numbered \(draftPreview)-01, \(draftPreview)-02, and so on.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
                if draftOverride == nil {
                    Text("Leave this blank to use the project's automatic numbering \u{2014} its prefix and starting number live in Project Settings.")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
                // States what actually happened and nothing more. This used to
                // announce a numbering collision for *any* failed sync, which
                // sent people off typing manual numbers to work around problems
                // (a rejected write, a dropped request) that had nothing to do
                // with numbering - the automatic number is picked by the server,
                // one report at a time, and is never chosen on this device.
                if report.syncStatus == .failed {
                    Text("This report hasn't synced yet \u{2014} the app keeps retrying in the background. Nothing is lost, and you can keep working on it offline.")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.destructive)
                }
                Spacer()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Report Number")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingNumberEditor = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // Always enabled: blank is a meaningful value here (it
                    // clears the override), so there's nothing to reject.
                    Button("Save") { saveReportNumber() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// Stores the typed string verbatim (or clears it), then the existing
    /// `touch()` does the rest. The override is a plain text column with no
    /// uniqueness constraint, so unlike the automatic `reportNumber` it can
    /// never be rejected by the server: `touch()` flips the report back to
    /// `.pending` and the next push upserts on `id`, and the reports *pull* only
    /// inserts rows it doesn't already have locally, so it can't clobber the
    /// edit in the meantime. Every line item's printed number follows along for
    /// free - they're formatted by embedding `report.displayNumber`, never
    /// stored.
    private func saveReportNumber() {
        defer { showingNumberEditor = false }
        let newValue = draftOverride
        guard newValue != report.displayNumberOverride else { return }
        report.displayNumberOverride = newValue
        touch()
    }

    // MARK: - Delete

    /// Local delete cascades to this report's items, photos and item references
    /// (see FieldReport's `deleteRule: .cascade` relationships); SyncService
    /// mirrors the delete to the server, which a local-only delete needs or the
    /// next pull would bring the report straight back. Then pop to the reports
    /// list, which drops the now-deleted row on its own.
    private func deleteReport() {
        SyncService.shared.deleteReport(report, modelContext: modelContext)
        dismiss()
    }

    /// `.level` sections carry their floor name into QuickCaptureFlowView;
    /// `.unassigned`/`.unclosed` create the item with no floor (nil).
    private func levelName(for key: ItemSectionKey) -> String? {
        if case .level(let name) = key { return name }
        return nil
    }

    /// Every row is editable in place except REPORT BY, which belongs to the
    /// report's creator and is display-only for everyone: same label-left /
    /// value-right layout throughout, with the read-only `Text` swapped for a
    /// control where editing is allowed. Report-owned fields go through
    /// `touch()`; CLIENT and PROJECT live on `Project`, so they go through
    /// `touchProject()` instead (and are disabled if, impossibly, the report has
    /// no project).
    private var metadataCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 10) {
                metadataFieldRow("CLIENT", placeholder: "Client name", text: Binding(
                    get: { report.project?.clientName ?? "" },
                    set: { newValue in
                        guard let project = report.project else { return }
                        project.clientName = newValue.isEmpty ? nil : newValue
                        touchProject()
                    }
                ))
                .disabled(report.project == nil)

                metadataFieldRow("PROJECT", placeholder: "Project name", text: Binding(
                    get: { report.project?.name ?? "" },
                    set: { newValue in
                        guard let project = report.project else { return }
                        project.name = newValue
                        touchProject()
                    }
                ))
                .disabled(report.project == nil)

                // The one row on this screen nobody can edit - not even its
                // author. A report has exactly one creator, fixed at the moment
                // it was created, and the server agrees: `reporter_id` is what
                // its RLS insert policy checks. Rendered with the same
                // label-left / value-right shape as the editable rows so it
                // reads as part of the same card, just without a field.
                metadataRow("REPORT BY") {
                    Text(report.reporterName.isEmpty ? "Unknown" : report.reporterName)
                        .font(FATextStyle.body)
                        .foregroundStyle(FAColor.navy)
                }

                metadataRow("DATE") {
                    DatePicker(
                        "DATE",
                        selection: Binding(
                            get: { report.reportDate },
                            set: { report.reportDate = $0; touch() }
                        ),
                        displayedComponents: .date
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }

                metadataRow("TIME") {
                    DatePicker(
                        "TIME",
                        selection: Binding(
                            get: { report.startTime },
                            set: { report.startTime = $0; touch() }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }

                // Free text rather than a picker: this doubles as the manual
                // override when the automatic lookup was empty (offline) or wrong.
                metadataFieldRow("WEATHER", placeholder: "Not recorded", text: Binding(
                    get: { report.weatherSummary ?? "" },
                    set: { report.weatherSummary = $0.isEmpty ? nil : $0; touch() }
                ))

                Divider()
                metadataFieldRow("COPIES", placeholder: "Owner / Contractor / Architect / File", text: Binding(
                    get: { report.copies ?? "" },
                    set: { report.copies = $0.isEmpty ? nil : $0; touch() }
                ))
            }
        }
    }

    private func metadataRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack {
            Text(label).font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            Spacer()
            value()
        }
    }

    private func metadataFieldRow(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        metadataRow(label) {
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                .font(FATextStyle.body)
                .foregroundStyle(FAColor.navy)
        }
    }

    /// Report-wide display switch, shared with the identical switch in the
    /// camera (both write this one value). It decides whether the location
    /// reference is printed - never whether it is recorded, which always
    /// happens where a calibrated plan and a fix exist. No existing card owns
    /// this, so it gets its own row.
    private var locationReferenceCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { report.includeLocationPhotos },
                    set: { report.includeLocationPhotos = $0; touch() }
                )) {
                    Text("SHOW LOCATION REFERENCES")
                        .font(FATextStyle.label)
                        .foregroundStyle(FAColor.midGray)
                }
                .tint(FAColor.accentOrange)
                Text("Show each item's map snippet in the report preview and export. References are still recorded either way, so you can turn this back on at any time.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
            }
        }
    }

    /// Report-wide display switch controlling whether items are grouped under
    /// floor/level heading bars in the preview and export. Mirrors
    /// `locationReferenceCard` in shape and placement.
    private var floorReferenceCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { report.includeFloorReferences },
                    set: { report.includeFloorReferences = $0; touch() }
                )) {
                    Text("SHOW FLOOR REFERENCES")
                        .font(FATextStyle.label)
                        .foregroundStyle(FAColor.midGray)
                }
                .tint(FAColor.accentOrange)
                Text("Group line items under floor/level headings in the report preview and export.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
            }
        }
    }

    /// The include toggle only controls whether the notes reach the export - the
    /// editor stays fully usable when it's off, just visually de-emphasized, so
    /// notes can still be written (or kept) for a later report.
    private var generalNotesCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("GENERAL NOTES").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                    Spacer()
                    DictationButton(
                        text: Binding(
                            get: { report.generalNotes ?? "" },
                            set: { report.generalNotes = $0.isEmpty ? nil : $0; touch() }
                        ),
                        isDictating: $isDictatingNotes
                    )
                }
                Toggle(isOn: Binding(
                    get: { report.includeGeneralNotes },
                    set: { report.includeGeneralNotes = $0; touch() }
                )) {
                    Text("Include in export")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
                .tint(FAColor.accentOrange)
                TextEditor(text: Binding(
                    get: { report.generalNotes ?? "" },
                    set: { report.generalNotes = $0.isEmpty ? nil : $0; touch() }
                ))
                .frame(minHeight: 90)
                .font(FATextStyle.body)
                .opacity(report.includeGeneralNotes ? 1 : 0.5)
                .disabled(isDictatingNotes)
            }
        }
    }

    // MARK: - Collapsible line-item sections

    /// Items belonging to a given section, per the bucketing rule: items with
    /// no `levelName` are "unclosed"; items whose `levelName` matches a
    /// current project floor belong to that floor; items whose `levelName`
    /// doesn't match any current floor (stale after a rename/delete) are
    /// "unassigned" rather than silently hidden.
    private func items(for key: ItemSectionKey) -> [FieldReportItem] {
        let levels = report.project?.levels ?? []
        switch key {
        case .level(let name):
            return report.sortedItems.filter { $0.levelName == name }
        case .unassigned:
            return report.sortedItems.filter { item in
                guard let l = item.levelName else { return false }
                return !levels.contains(l)
            }
        case .unclosed:
            return report.sortedItems.filter { $0.levelName == nil }
        }
    }

    /// The whole section - header included - is a drop target, which is what
    /// makes a *collapsed* section a legal destination: you can drop onto its
    /// header without expanding it first. Row-level drop targets sit inside and
    /// win the hit test when the finger is actually over a row, so this outer
    /// destination handles the header, the padding and the empty-state text,
    /// where the only sensible meaning is "append to the end of this section".
    private func section(_ key: ItemSectionKey, title: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(key, title: title, count: sectionBadgeCount(key))
            if collapsedSections.contains(key), dropTargetSection == key, acceptsCrossSectionDrops(key) {
                Text("Release to move here")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.accentOrange)
            }
            if !collapsedSections.contains(key) {
                sectionBody(key)
            }
        }
        .contentShape(Rectangle())
        .dropDestination(for: LineItemDragPayload.self) { payloads, _ in
            handleDrop(payloads, destination: key, insertingAt: nil)
        } isTargeted: { targeted in
            withAnimation(.easeInOut(duration: 0.15)) {
                if targeted {
                    dropTargetSection = key
                } else if dropTargetSection == key {
                    dropTargetSection = nil
                }
            }
        }
    }

    private func sectionBadgeCount(_ key: ItemSectionKey) -> Int {
        let base = items(for: key).count
        if key == .unclosed {
            return base + report.openItemsFromPriorVisits.count + report.itemReferences.count
        }
        return base
    }

    private func sectionHeader(_ key: ItemSectionKey, title: String, count: Int) -> some View {
        HStack {
            Button {
                toggle(key)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsedSections.contains(key) ? "chevron.right" : "chevron.down")
                    Text(title).font(FATextStyle.sectionTitle).foregroundStyle(FAColor.navy)
                    if count > 0 {
                        Text("\(count)").font(FATextStyle.caption).foregroundStyle(FAColor.midGray)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Menu {
                Button { quickCaptureTarget = key } label: { Label("Take Photos", systemImage: "camera") }
                Button { galleryImportTarget = key } label: { Label("Import from Gallery", systemImage: "photo.on.rectangle") }
                Button { importTarget = key } label: { Label("Import from Previous Report", systemImage: "arrow.uturn.backward") }
            } label: {
                Image(systemName: "plus.circle.fill").foregroundStyle(FAColor.accentOrange)
            }
        }
        // Negative padding on the highlight shapes keeps the header's own layout
        // byte-for-byte identical while letting the drag affordance bleed out
        // around it, so nothing shifts when a drag starts or ends.
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(FAColor.accentOrange.opacity(isDropHighlighted(key) ? 0.12 : 0))
                .padding(-8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(FAColor.accentOrange, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                .padding(-8)
                .opacity(isDropHighlighted(key) ? 1 : 0)
        )
    }

    /// `.unassigned` deliberately never highlights as a cross-section target:
    /// that bucket exists only to surface items whose `levelName` no longer
    /// matches a real floor, so there is no floor name a drop could assign.
    private func acceptsCrossSectionDrops(_ key: ItemSectionKey) -> Bool {
        key != .unassigned
    }

    private func isDropHighlighted(_ key: ItemSectionKey) -> Bool {
        dropTargetSection == key && acceptsCrossSectionDrops(key)
    }

    @ViewBuilder
    private func sectionBody(_ key: ItemSectionKey) -> some View {
        if key == .unclosed {
            let priorItems = report.openItemsFromPriorVisits
            let unclosedItems = items(for: .unclosed)
            let references = report.sortedItemReferences
            if priorItems.isEmpty && unclosedItems.isEmpty && references.isEmpty {
                Text("No unclosed items yet. Use + to add one.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(priorItems) { item in
                        OpenItemReviewCard(item: item, onResolved: { resolve(item) })
                    }
                    if !unclosedItems.isEmpty {
                        reorderableStack {
                            ForEach(Array(unclosedItems.enumerated()), id: \.element.id) { index, item in
                                draggableRow(item, in: .unclosed, at: index)
                            }
                        }
                    }
                    ForEach(references) { reference in
                        ImportedItemReferenceRow(
                            origin: reference.originItem(in: modelContext),
                            note: reference.note,
                            onRemove: { remove(reference) }
                        )
                    }
                }
            }
        } else {
            let sectionItems = items(for: key)
            if sectionItems.isEmpty {
                Text("No items yet. Use + to add one.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
            } else {
                reorderableStack {
                    ForEach(Array(sectionItems.enumerated()), id: \.element.id) { index, item in
                        draggableRow(item, in: key, at: index)
                    }
                }
            }
        }
    }

    // MARK: - Drag and drop

    /// Rows in a reorderable stack carry 5pt of vertical padding each so their
    /// drop regions meet in the middle of the 10pt gap between cards - without
    /// it, a drop that lands *between* two rows falls through to the section's
    /// own drop target and gets appended to the end, which reads as a bug. The
    /// stack's own -5pt padding cancels the outer edges so the section's
    /// on-screen spacing is unchanged.
    private func reorderableStack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.vertical, -5)
    }

    /// One line item row: tappable (NavigationLink, unchanged), draggable by
    /// touch-and-hold, and itself a drop target so another item can be dropped
    /// *onto* it to take its position - within the same section (reorder) or
    /// from a different section (reassign + insert at this position).
    private func draggableRow(_ item: FieldReportItem, in key: ItemSectionKey, at index: Int) -> some View {
        SwipeToDeleteRow(
            isOpen: Binding(
                get: { swipeOpenItemID == item.id },
                set: { open in
                    if open { swipeOpenItemID = item.id }
                    else if swipeOpenItemID == item.id { swipeOpenItemID = nil }
                }
            ),
            onDelete: { itemPendingDelete = item }
        ) {
            NavigationLink(destination: LineItemCaptureView(item: item)) {
                LineItemRow(
                    item: item,
                    reportDisplayNumber: report.displayNumber,
                    isRecentlyMoved: recentlyMovedItemID == item.id
                )
            }
            .buttonStyle(.plain)
        }
        .draggable(LineItemDragPayload(itemID: item.id)) {
            // Lift preview: the row itself, so what you pick up looks like what
            // you grabbed. Width is bounded because the preview is laid out
            // free of the parent's width.
            LineItemRow(item: item, reportDisplayNumber: report.displayNumber)
                .frame(width: 280)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            // Insertion bar, drawn as an overlay so it never reflows the stack
            // while the finger moves between rows.
            Capsule()
                .fill(FAColor.accentOrange)
                .frame(height: 3)
                .padding(.horizontal, 4)
                .offset(y: 1)
                .opacity(dropTargetItemID == item.id ? 1 : 0)
        }
        .dropDestination(for: LineItemDragPayload.self) { payloads, _ in
            handleDrop(payloads, destination: key, insertingAt: index)
        } isTargeted: { targeted in
            withAnimation(.easeInOut(duration: 0.15)) {
                if targeted {
                    dropTargetItemID = item.id
                } else if dropTargetItemID == item.id {
                    dropTargetItemID = nil
                }
            }
        }
    }

    /// Item numbers are positional, so this renumbers later items. The reorder
    /// audit is deliberately not reused: its sheet's "Cancel" undoes by restoring
    /// sort orders, which cannot bring a deleted item back.
    private func confirmDelete(_ item: FieldReportItem) {
        itemPendingDelete = nil
        swipeOpenItemID = nil
        withAnimation(.snappy) {
            SyncService.shared.deleteItem(item, modelContext: modelContext)
        }
        SyncService.shared.triggerSync()
    }

    /// `insertingAt` is the index of the row that was dropped on, or nil when
    /// the drop landed on the section chrome (header of a collapsed section,
    /// empty-state text, padding) which means "append to the end".
    private func handleDrop(
        _ payloads: [LineItemDragPayload],
        destination: ItemSectionKey,
        insertingAt index: Int?
    ) -> Bool {
        defer {
            dropTargetSection = nil
            dropTargetItemID = nil
        }
        guard let payload = payloads.first else { return false }

        // Taken before the mutation: printed numbers are positional, so the old
        // labels can't be recovered afterwards.
        let audit = beginReorderAudit()

        var outcome = DropOutcome.rejected
        withAnimation(.snappy) {
            outcome = performMove(payload.itemID, to: destination, insertingAt: index)
        }

        switch outcome {
        case .rejected:
            return false
        case .reordered:
            reorderFeedback += 1
        case .movedBetweenSections:
            crossSectionFeedback += 1
            flashRecentlyMoved(payload.itemID)
        }
        finishReorderAudit(audit)
        return true
    }

    // MARK: - Renumbering audit

    private func beginReorderAudit() -> ReorderAudit {
        let items = report.sortedItems
        let snapshots = items.map {
            ItemOrderSnapshot(item: $0, sortOrder: $0.sortOrder, levelName: $0.levelName)
        }
        let labels = items.map { ($0.id, $0.displayNumber(reportDisplayNumber: report.displayNumber)) }
        return ReorderAudit(snapshots: snapshots, labels: Dictionary(uniqueKeysWithValues: labels))
    }

    /// Items whose printed number is not what it was before the move.
    private func changedLabels(since audit: ReorderAudit) -> [(item: FieldReportItem, oldLabel: String, newLabel: String)] {
        report.sortedItems.compactMap { item in
            guard let oldLabel = audit.labels[item.id] else { return nil }
            let newLabel = item.displayNumber(reportDisplayNumber: report.displayNumber)
            guard oldLabel != newLabel else { return nil }
            return (item, oldLabel, newLabel)
        }
    }

    /// Raises the confirmation sheet when - and only when - the move changed the
    /// printed number of an item that a LATER report explicitly cites. Any other
    /// reorder is left alone: numbers being positional means practically every
    /// drag changes some number, and warning about all of them would be noise.
    private func finishReorderAudit(_ audit: ReorderAudit) {
        let changes = changedLabels(since: audit)
        guard !changes.isEmpty else { return }

        var citingByID: [UUID: FieldReport] = [:]
        var citedChanges: [LabelChange] = []
        for change in changes {
            let citing = ItemReferenceAuditService.citingReports(for: change.item, in: modelContext)
            guard !citing.isEmpty else { continue }
            for citingReport in citing { citingByID[citingReport.id] = citingReport }
            citedChanges.append(
                LabelChange(
                    oldLabel: change.oldLabel,
                    newLabel: change.newLabel,
                    title: displayTitle(title: change.item.title, description: change.item.itemDescription)
                )
            )
        }
        guard !citedChanges.isEmpty else { return }

        let replacements = Dictionary(
            changes.map { ($0.oldLabel, $0.newLabel) },
            uniquingKeysWith: { first, _ in first }
        )
        renumberWarning = RenumberWarning(
            changes: citedChanges,
            citingReportNumbers: sortedReportNumbers(citingByID),
            mentions: staleMentions(for: replacements),
            replacements: replacements,
            audit: audit
        )
    }

    private func sortedReportNumbers(_ reportsByID: [UUID: FieldReport]) -> [String] {
        reportsByID.values
            .sorted { ($0.reportDate, $0.createdAt) < ($1.reportDate, $1.createdAt) }
            .map(\.displayNumber)
    }

    /// Hand-typed occurrences of any number this move changed, anywhere in the
    /// project. Scanned for every changed label, not just the cited ones - a
    /// stale number in someone's notes is equally wrong either way.
    private func staleMentions(for replacements: [String: String]) -> [ItemReferenceAuditService.StaleNumberMention] {
        guard let project = report.project else { return [] }
        return replacements.keys.flatMap {
            ItemReferenceAuditService.staleNumberMentions(oldLabel: $0, in: project)
        }
    }

    /// Puts every item back where it was. The values are restored exactly; the
    /// rows are then marked dirty rather than having their sync status restored,
    /// so the undo reaches the server too - the move may already have been
    /// pushed, and a `.synced` row with locally-rolled-back ordering would just
    /// be overwritten again by the next pull.
    private func cancelRenumber(_ warning: RenumberWarning) {
        renumberWarning = nil
        withAnimation(.snappy) {
            for snapshot in warning.audit.snapshots {
                let item = snapshot.item
                guard item.sortOrder != snapshot.sortOrder || item.levelName != snapshot.levelName else { continue }
                item.sortOrder = snapshot.sortOrder
                item.levelName = snapshot.levelName
                touch(item)
            }
            touch()
        }
    }

    /// Keeps the new order. The optional text rewrite runs here, after the
    /// reorder is committed, so it can only ever write labels that are already
    /// true.
    private func keepRenumber(_ warning: RenumberWarning, updatingTextMentions: Bool) {
        renumberWarning = nil
        guard updatingTextMentions, !warning.mentions.isEmpty else { return }
        ItemReferenceAuditService.applyRewrites(warning.mentions, replacements: warning.replacements)
        touch()
    }

    /// Cross-section drops can land far off screen, so the moved card gets a
    /// short orange outline: scrolling to it afterwards still shows *which*
    /// item just moved, without the user having to watch the animation.
    private func flashRecentlyMoved(_ itemID: UUID) {
        withAnimation(.easeInOut(duration: 0.2)) { recentlyMovedItemID = itemID }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard recentlyMovedItemID == itemID else { return }
            withAnimation(.easeOut(duration: 0.3)) { recentlyMovedItemID = nil }
        }
    }

    private enum DropOutcome {
        case rejected
        case reordered
        case movedBetweenSections
    }

    /// Sections in the order they render, which is also the order the flat
    /// `sortOrder` sequence is rebuilt in - so the export/preview order (which
    /// reads `report.sortedItems` flat) always matches what's on screen.
    private var orderedSectionKeys: [ItemSectionKey] {
        ((report.project?.levels ?? []).map { ItemSectionKey.level($0) }) + [.unassigned, .unclosed]
    }

    /// Which section an item currently lives in - the inverse of `items(for:)`.
    private func sectionKey(for item: FieldReportItem) -> ItemSectionKey {
        guard let level = item.levelName else { return .unclosed }
        return (report.project?.levels ?? []).contains(level) ? .level(level) : .unassigned
    }

    /// The single mutation behind both drag outcomes.
    ///
    /// Same-section: the section's items are moved in a local array copy, then
    /// every item on the report is renumbered so `sortOrder` stays a gapless
    /// 0...n sequence with no duplicates.
    ///
    /// Cross-section: `levelName` is rewritten to the destination floor (nil
    /// for "Unclosed Items"), the item is spliced into the destination
    /// section's ordering, and the same global renumbering runs.
    private func performMove(
        _ itemID: UUID,
        to destination: ItemSectionKey,
        insertingAt index: Int?
    ) -> DropOutcome {
        // Rejects anything that isn't one of *this* report's own items, which
        // covers foreign drags and stale payloads.
        guard let item = report.items.first(where: { $0.id == itemID }) else { return .rejected }
        let source = sectionKey(for: item)
        guard source == destination || acceptsCrossSectionDrops(destination) else { return .rejected }

        // Snapshot every section before mutating, so no computed property is
        // re-read against half-updated sortOrder/levelName values.
        var ordering: [ItemSectionKey: [FieldReportItem]] = [:]
        for key in orderedSectionKeys { ordering[key] = items(for: key) }

        var destinationItems = ordering[destination] ?? []

        if source == destination {
            guard let from = destinationItems.firstIndex(where: { $0.id == itemID }) else { return .rejected }
            let target = min(max(index ?? destinationItems.count, 0), destinationItems.count)
            // `move(fromOffsets:toOffset:)` inserts *before* toOffset, so a
            // downward move needs +1 for the dragged row to end up at `target`.
            let to = target > from ? target + 1 : target
            // Dropping a row on itself (or on the gap it already occupies) is
            // accepted but changes nothing - no churn, no sync traffic.
            guard to != from, to != from + 1 else { return .reordered }
            destinationItems.move(fromOffsets: IndexSet(integer: from), toOffset: to)
            ordering[destination] = destinationItems
            renumber(using: ordering)
            touch()
            return .reordered
        }

        var sourceItems = ordering[source] ?? []
        sourceItems.removeAll { $0.id == itemID }
        ordering[source] = sourceItems

        let insertAt = min(max(index ?? destinationItems.count, 0), destinationItems.count)
        destinationItems.insert(item, at: insertAt)
        ordering[destination] = destinationItems

        item.levelName = levelName(for: destination)
        touch(item)
        renumber(using: ordering)
        touch()
        return .movedBetweenSections
    }

    /// Rewrites `sortOrder` across the whole report from the given per-section
    /// ordering: sequential 0...n in on-screen section order, no gaps, no
    /// duplicates. Only items whose value actually changes are marked dirty.
    private func renumber(using ordering: [ItemSectionKey: [FieldReportItem]]) {
        var next = 0
        for key in orderedSectionKeys {
            for item in ordering[key] ?? [] {
                if item.sortOrder != next {
                    item.sortOrder = next
                    touch(item)
                }
                next += 1
            }
        }
    }

    private func toggle(_ key: ItemSectionKey) {
        if collapsedSections.contains(key) {
            collapsedSections.remove(key)
        } else {
            collapsedSections.insert(key)
        }
    }

    // MARK: - Open items (carried forward from prior site visits)

    /// Byte-for-byte the same logic as the former `OpenItemsImportView.resolve(_:)`:
    /// closes out the original item and seeds a fresh, separately-numbered
    /// item in this report for documenting the fix/update.
    private func resolve(_ original: FieldReportItem) {
        original.status = .resolved
        original.updatedAt = .now
        if original.syncStatus == .synced { original.syncStatus = .pending }

        let nextSequence = (report.items.map(\.localSequenceNumber).max() ?? 0) + 1
        let newItem = FieldReportItem(
            report: report,
            localSequenceNumber: nextSequence,
            levelName: original.levelName,
            title: original.title,
            locationDetail: original.locationDetail,
            itemDescription: original.itemDescription,
            sortOrder: (report.items.map(\.sortOrder).max() ?? -1) + 1,
            carriedFromItemID: original.id,
            createdByUserID: AuthService.shared.currentUserID ?? UUID()
        )
        modelContext.insert(newItem)
        try? modelContext.save()
        SyncService.shared.triggerSync()
    }

    // MARK: - Imported item references

    /// Un-cites a previously imported item. Deleting the reference row touches
    /// nothing about the origin item itself - it stays exactly as it is on its
    /// own report. See SyncService.deleteItemReference for why this delete has
    /// to reach the server (a local-only delete would be undone by the next pull).
    private func remove(_ reference: FieldReportItemReference) {
        SyncService.shared.deleteItemReference(reference, modelContext: modelContext)
        touch()
    }

    /// Item-level half of the `touch()` pattern: marks one item dirty for sync
    /// without saving (the caller's `touch()` does the single save + sync).
    private func touch(_ item: FieldReportItem) {
        item.updatedAt = .now
        if item.syncStatus == .synced { item.syncStatus = .pending }
    }

    private func touch() {
        report.updatedAt = .now
        if report.syncStatus == .synced { report.syncStatus = .pending }
        try? modelContext.save()
        SyncService.shared.triggerSync()
    }

    /// Project-level twin of `touch()`, for the CLIENT and PROJECT rows: those
    /// two fields genuinely live on `Project`, so the *project* is what gets
    /// marked dirty. Mirrors ProjectSettingsView's own private touch() rather
    /// than reaching into it.
    private func touchProject() {
        guard let project = report.project else { return }
        project.updatedAt = .now
        if project.syncStatus == .synced { project.syncStatus = .pending }
        try? modelContext.save()
        SyncService.shared.triggerSync()
    }
}

/// Falls back to a truncated snippet of the description when there's no title,
/// and only drops to "No description yet" when both are empty - "Untitled item"
/// read as broken/missing data to testers even when the item had real content.
private func displayTitle(title: String, description: String?) -> String {
    guard title.isEmpty else { return title }
    guard let description, !description.isEmpty else { return "No description yet" }
    let snippetLimit = 50
    if description.count > snippetLimit {
        return String(description.prefix(snippetLimit)) + "\u{2026}"
    }
    return description
}

private struct LineItemRow: View {
    let item: FieldReportItem
    let reportDisplayNumber: String
    /// Post-drop acknowledgment only - thickens/tints the existing border for a
    /// beat. The card's styling is otherwise untouched.
    var isRecentlyMoved: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayNumber(reportDisplayNumber: reportDisplayNumber))
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.accentOrange)
                Text(displayTitle(title: item.title, description: item.itemDescription))
                    .font(FATextStyle.bodyBold)
                    .foregroundStyle(FAColor.navy)
                if let level = item.levelName {
                    Text(level)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
            }
            Spacer()
            Text("\(item.photos.count) photo\(item.photos.count == 1 ? "" : "s")")
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)
        }
        .padding(12)
        .background(FAColor.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    isRecentlyMoved ? FAColor.accentOrange : FAColor.borderGray,
                    lineWidth: isRecentlyMoved ? 2 : 1
                )
        )
    }
}

/// One item cited from an earlier report. The number shown is the **origin's
/// own** "[origin report#]-NN", never a number in this report's sequence - that
/// preservation is the entire reason references exist instead of duplicated
/// items. `origin` is nil when this device has the reference but not yet the
/// report it points into (e.g. right after joining a project); that renders as
/// a muted "sync pending" row so the citation is visibly accounted for rather
/// than silently missing, and stays removable either way.
private struct ImportedItemReferenceRow: View {
    let origin: FieldReportItem?
    let note: String?
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                    Text(originDisplayNumber)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.accentOrange)
                }
                if let origin {
                    Text(displayTitle(title: origin.title, description: origin.itemDescription))
                        .font(FATextStyle.bodyBold)
                        .foregroundStyle(FAColor.navy)
                    if let description = origin.itemDescription, !description.isEmpty {
                        Text(description)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.midGray)
                            .lineLimit(2)
                    }
                } else {
                    Text("Reference unavailable \u{2014} sync pending")
                        .font(FATextStyle.bodyBold)
                        .foregroundStyle(FAColor.midGray)
                }
                if let note, !note.isEmpty {
                    Text(note)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                        .italic()
                }
            }
            Spacer()
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(FAColor.destructive)
            .accessibilityLabel("Remove imported item \(originDisplayNumber)")
        }
        .padding(12)
        .background(FAColor.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(FAColor.borderGray, lineWidth: 1)
        )
    }

    private var originDisplayNumber: String {
        guard let origin else { return "\u{2014}" }
        return origin.displayNumber(reportDisplayNumber: origin.report?.displayNumber ?? "\u{2014}")
    }
}

/// Shown after a drag that changed the printed number of an item some later
/// report cites. It states the one consequence that can't be undone - paperwork
/// already in a client's hands - and nothing more, so it stays worth reading.
/// There is no swipe-to-dismiss: leaving without choosing would silently mean
/// "renumber anyway".
private struct RenumberWarningSheet: View {
    let changes: [LabelChange]
    let citingReportNumbers: [String]
    let mentionCount: Int
    let onCancel: () -> Void
    let onKeep: () -> Void
    let onKeepAndUpdate: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    changesCard
                    citingCard
                    consequencesCard
                    buttons
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Item Numbers Changed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var changesCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 10) {
                Text("RENUMBERED").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                ForEach(changes) { change in
                    changeRow(change)
                }
            }
        }
    }

    private func changeRow(_ change: LabelChange) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(change.oldLabel)
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
                Image(systemName: "arrow.right")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
                Text(change.newLabel)
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.accentOrange)
            }
            Text(change.title)
                .font(FATextStyle.body)
                .foregroundStyle(FAColor.navy)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var citingCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                Text("CITED BY LATER REPORTS").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                ForEach(citingReportNumbers, id: \.self) { number in
                    Text("Report \(number)")
                        .font(FATextStyle.body)
                        .foregroundStyle(FAColor.navy)
                }
            }
        }
    }

    private var consequencesCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Those reports point at the item itself, so their on-screen copies \u{2014} and anything you export from now on \u{2014} follow the new number automatically. Nothing to rewrite.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
                Text("A PDF or Word file you have already sent to a client still shows the old number. That copy can't be updated.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.destructive)
            }
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            if mentionCount > 0 {
                Button(updateButtonTitle, action: onKeepAndUpdate)
                    .buttonStyle(FAPrimaryButtonStyle())
                Text("Numbers typed into notes and descriptions by hand don't follow along on their own. This rewrites them.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
                Button("Renumber Anyway", action: onKeep)
                    .buttonStyle(FASecondaryButtonStyle())
            } else {
                Button("Renumber Anyway", action: onKeep)
                    .buttonStyle(FAPrimaryButtonStyle())
            }
            Text("Cancel puts the items back in their original order.")
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var updateButtonTitle: String {
        "Update \(mentionCount) Text Mention\(mentionCount == 1 ? "" : "s")"
    }
}

/// One carried-forward open item awaiting review inside the "Unclosed Items"
/// section. The former "Still Open" action was a no-op (it only hid the card
/// for the current view session) and has been dropped; "Resolved / Has
/// Updates" keeps its original behavior via `ReportDetailView.resolve(_:)`.
private struct OpenItemReviewCard: View {
    let item: FieldReportItem
    let onResolved: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(displayTitle(title: item.title, description: item.itemDescription))
                .font(FATextStyle.bodyBold)
                .foregroundStyle(FAColor.navy)
            if let description = item.itemDescription, !description.isEmpty {
                Text(description)
                    .font(FATextStyle.body)
                    .foregroundStyle(FAColor.midGray)
                    .lineLimit(3)
            }
            Text("First noted \(item.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)

            Button("Resolved / Has Updates", action: onResolved)
                .buttonStyle(FAPrimaryButtonStyle())
        }
        .padding(12)
        .background(FAColor.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(FAColor.borderGray, lineWidth: 1)
        )
    }
}

// MARK: - Swipe to delete

/// Reveals a red Delete button behind a row on a left swipe. The rows live in a
/// plain VStack (not a `List`), so `.swipeActions` isn't available. The drag is
/// a `simultaneousGesture` that only engages when the motion is predominantly
/// horizontal, so vertical scrolling, the long-press drag-and-drop and the
/// row's NavigationLink tap are left alone.
private struct SwipeToDeleteRow<Content: View>: View {
    @Binding var isOpen: Bool
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    private let revealWidth: CGFloat = 88

    /// The in-flight drag. `@GestureState`, not `@State`: a drag that is
    /// cancelled rather than ended (the long-press drag-and-drop taking over,
    /// the ScrollView claiming the touch) never calls `onEnded`, and plain
    /// state would leave the row stuck half-open with a stale direction lock.
    private struct DragState {
        var isHorizontal: Bool?
        var translation: CGFloat = 0
    }
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var drag = DragState()

    private var offset: CGFloat {
        let base: CGFloat = isOpen ? -revealWidth : 0
        guard drag.isHorizontal == true else { return base }
        return min(0, max(-revealWidth * 1.4, base + drag.translation))
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(role: .destructive) {
                onDelete()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                    Text("Delete").font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity)
                .background(Color.red, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .opacity(offset < 0 ? 1 : 0)
            .accessibilityHidden(!isOpen)

            content()
                .offset(x: offset)
                .overlay {
                    // While open, a tap anywhere on the row closes it instead of
                    // navigating.
                    if isOpen {
                        Color.clear
                            .contentShape(Rectangle())
                            .offset(x: offset)
                            .onTapGesture { isOpen = false }
                    }
                }
        }
        .animation(.snappy, value: isOpen)
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .updating($drag) { value, state, _ in
                    if state.isHorizontal == nil {
                        state.isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                    }
                    state.translation = value.translation.width
                }
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    let base: CGFloat = isOpen ? -revealWidth : 0
                    isOpen = base + value.translation.width < -revealWidth / 2
                }
        )
    }
}
