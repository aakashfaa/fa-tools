//
//  FieldReport.swift
//  FA Tools
//
//  `reportNumber` is nil until the server assigns it transactionally on first
//  sync (see Supabase trigger `assign_report_number`). The server is the only
//  thing that ever picks a number - the client never guesses one, so two people
//  creating reports offline in the same project can't collide.
//
//  Until a number arrives the UI shows `localSequenceNumber` behind the word
//  DRAFT - the report is fully usable and exportable offline regardless of
//  whether it has synced yet. That counter is a *draft* ordinal only: it counts
//  the project's still-unnumbered reports (1, 2, 3...) and resets as they get
//  real numbers, so it can never be mistaken for the next project number the
//  way the old "DRAFT-N" (N = max report number + 1) reads.
//

import Foundation
import SwiftData

@Model
final class FieldReport {
    @Attribute(.unique) var id: UUID
    var project: Project?
    var reportNumber: Int?
    var localSequenceNumber: Int
    var reportDate: Date
    var title: String
    /// Who created this report. Set once, at creation, from the signed-in
    /// account and never editable afterwards by anyone (the "REPORT BY" row in
    /// ReportDetailView is display-only) - a collaborative report has exactly
    /// one author, and `reporter_id` is what the server's RLS insert policy
    /// checks. `reporterName` is a local display cache of that account's name;
    /// the server only stores the id, so SyncService resolves the name from
    /// `profiles` when pulling reports written by other people.
    var reporterUserID: UUID
    var reporterName: String
    var weatherSummary: String?
    var startTime: Date
    var generalNotes: String?
    var copies: String?
    /// Export preferences - both default true. Let the user exclude general
    /// notes or the auto-generated map/location photos from this specific
    /// report's preview/export without deleting the underlying data.
    /// Inline defaults (not just the init parameter defaults below) are
    /// required here - SwiftData's automatic lightweight migration needs a
    /// literal default on the property itself to backfill this column on
    /// FieldReport rows that already exist on disk from before this field
    /// existed. Without it, opening an existing store throws and
    /// AppModelContainer.make()'s fatalError() takes the app down at launch.
    var includeGeneralNotes: Bool = true
    var includeLocationPhotos: Bool = true
    var includeFloorReferences: Bool = true
    /// How large item photos print (see ReportPhotoSize). Stored as the raw
    /// string with an inline default for the same lightweight-migration reason
    /// as the include* flags above.
    var photoSizeRaw: String = ReportPhotoSize.medium.rawValue
    /// Free-form override for this one report's printed number (e.g.
    /// "ABC007"), replacing the prefix+sequence computation entirely when
    /// set. Optional, so `nil` is always a safe default for existing rows -
    /// no inline-default migration risk the way a non-optional field has.
    var displayNumberOverride: String?
    var statusRaw: String
    var createdAt: Date
    var updatedAt: Date
    var syncStatusRaw: String

    @Relationship(deleteRule: .cascade, inverse: \FieldReportItem.report)
    var items: [FieldReportItem] = []

    /// Line items imported ("cited") from earlier reports. These are reference
    /// rows only - they never become numbered items of this report, so the
    /// origin's own number keeps showing. See FieldReportItemReference.
    @Relationship(deleteRule: .cascade, inverse: \FieldReportItemReference.report)
    var itemReferences: [FieldReportItemReference] = []

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    var photoSize: ReportPhotoSize {
        get { ReportPhotoSize(rawValue: photoSizeRaw) ?? .medium }
        set { photoSizeRaw = newValue.rawValue }
    }

    /// The printed report number: a manual free-form override if one's been
    /// set, else the project's letter prefix + the zero-padded assigned
    /// sequence number once synced, else a clearly-marked provisional value.
    /// Item numbers ("<this>-NN") inherit whatever this returns automatically
    /// since they're formatted by embedding this string, never stored
    /// separately - renaming a report's number updates its items for free.
    var displayNumber: String {
        if let displayNumberOverride, !displayNumberOverride.isEmpty {
            return displayNumberOverride
        }
        if let reportNumber {
            let prefix = project?.reportNumberPrefix ?? "F"
            return "\(prefix)\(String(format: "%03d", reportNumber))"
        }
        return "DRAFT \(localSequenceNumber)"
    }

    init(
        id: UUID = UUID(),
        project: Project?,
        localSequenceNumber: Int,
        reportDate: Date = .now,
        title: String = "Site Visit",
        reporterUserID: UUID,
        reporterName: String,
        weatherSummary: String? = nil,
        startTime: Date = .now,
        generalNotes: String? = nil,
        copies: String? = nil,
        includeGeneralNotes: Bool = true,
        includeLocationPhotos: Bool = true,
        includeFloorReferences: Bool = true
    ) {
        self.id = id
        self.project = project
        self.localSequenceNumber = localSequenceNumber
        self.reportDate = reportDate
        self.title = title
        self.reporterUserID = reporterUserID
        self.reporterName = reporterName
        self.weatherSummary = weatherSummary
        self.startTime = startTime
        self.generalNotes = generalNotes
        self.copies = copies
        self.includeGeneralNotes = includeGeneralNotes
        self.includeLocationPhotos = includeLocationPhotos
        self.includeFloorReferences = includeFloorReferences
        self.statusRaw = "draft"
        self.createdAt = .now
        self.updatedAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }

    /// Items flagged "open" on any *other* report for this project that
    /// haven't since been resolved - shown in the "Open Items from Prior
    /// Site Visits" table. Shared by the preview screen and the docx builder
    /// so both stay in sync.
    var openItemsFromPriorVisits: [FieldReportItem] {
        guard let project else { return [] }
        return project.reports
            .filter { $0.id != id }
            .flatMap(\.items)
            .filter { $0.status == .open }
            .sorted { $0.createdAt < $1.createdAt }
    }

    var sortedItems: [FieldReportItem] {
        items.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    var sortedItemReferences: [FieldReportItemReference] {
        itemReferences.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// The origin items behind `itemReferences`, resolved through the project's
    /// own object graph (so no ModelContext is needed and the docx builder can
    /// use this too), in reference order. References whose origin isn't on this
    /// device yet are skipped here - ReportDetailView surfaces those separately
    /// as a "sync pending" placeholder instead of silently dropping them.
    var referencedOriginItems: [FieldReportItem] {
        guard let project else { return [] }
        let itemsByID = Dictionary(
            project.reports.flatMap(\.items).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return sortedItemReferences.compactMap { itemsByID[$0.originItemID] }
    }

    /// Single row source for the unified "Open / Referenced Items" table, shared
    /// by ReportPreviewView and DocxBodyBuilder so the on-screen preview and the
    /// exported .docx can never diverge. Deduplicated: an item that is both
    /// still flagged open on a prior report *and* explicitly cited here appears
    /// once. Every row renders against its **own** report's display number.
    var openAndReferencedItems: [FieldReportItem] {
        var seen = Set<UUID>()
        var merged: [FieldReportItem] = []
        for item in referencedOriginItems + openItemsFromPriorVisits {
            guard seen.insert(item.id).inserted else { continue }
            merged.append(item)
        }
        return merged
    }

    /// Heading for the `openAndReferencedItems` table. Lives here rather than in
    /// either renderer so the preview and the .docx print the identical string.
    var openAndReferencedItemsHeading: String {
        referencedOriginItems.isEmpty
            ? "Open Items from Prior Site Visits"
            : "Open & Referenced Items from Prior Site Visits"
    }
}
