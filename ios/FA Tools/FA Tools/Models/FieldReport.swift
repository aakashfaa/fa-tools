//
//  FieldReport.swift
//  FA Tools
//
//  `reportNumber` is nil until the server assigns it transactionally on first
//  sync (see Supabase trigger `assign_report_number`). Until then the UI shows
//  `localSequenceNumber` with a "Draft" badge - the report is fully usable and
//  exportable offline regardless of whether it has synced yet.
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
    var reporterUserID: UUID
    var reporterName: String
    var weatherSummary: String?
    var startTime: Date
    var generalNotes: String?
    var copies: String?
    var statusRaw: String
    var createdAt: Date
    var updatedAt: Date
    var syncStatusRaw: String

    @Relationship(deleteRule: .cascade, inverse: \FieldReportItem.report)
    var items: [FieldReportItem] = []

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    /// "[###]" as shown on the printed report: the real number once synced,
    /// otherwise a clearly-marked provisional value.
    var displayNumber: String {
        if let reportNumber {
            return String(format: "%03d", reportNumber)
        }
        return "DRAFT-\(localSequenceNumber)"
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
        copies: String? = nil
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
        items.sorted { $0.sortOrder < $1.sortOrder }
    }
}
