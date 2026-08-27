//
//  FieldReportItemReference.swift
//  FA Tools
//
//  A citation of one line item from a PAST field report inside the CURRENT
//  report ("import from a previous report"). Deliberately NOT a duplicated
//  FieldReportItem: duplicating would push the row through the server's
//  `assign_item_number()` trigger and hand it a number in *this* report's
//  sequence, when the whole point is that an imported item keeps showing its
//  origin's own "[report#]-NN" (e.g. 003-05 stays 003-05 when cited by
//  report 007).
//
//  `originItemID` is a bare UUID rather than a SwiftData relationship, matching
//  the existing `FieldReportItem.carriedFromItemID` convention - the origin
//  item may live in a report this device hasn't pulled yet, so the link is
//  resolved lazily via `originItem(in:)` and is allowed to come back nil.
//
//  Mirrors `field_report_item_references` exactly: no `updated_at` column
//  server-side (a reference is created once and never edited in place), so
//  there's no `updatedAt` here either.
//

import Foundation
import SwiftData

@Model
final class FieldReportItemReference {
    @Attribute(.unique) var id: UUID
    var report: FieldReport?
    var originItemID: UUID
    var note: String?
    var sortOrder: Int
    var createdByUserID: UUID
    var createdAt: Date
    var syncStatusRaw: String

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        report: FieldReport?,
        originItemID: UUID,
        note: String? = nil,
        sortOrder: Int = 0,
        createdByUserID: UUID
    ) {
        self.id = id
        self.report = report
        self.originItemID = originItemID
        self.note = note
        self.sortOrder = sortOrder
        self.createdByUserID = createdByUserID
        self.createdAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }

    /// Resolves the origin item in this SwiftData store. Always present for a
    /// same-device import (the picker only offers items it just read out of
    /// `report.sortedItems`); may be nil on another device that pulled this
    /// reference before pulling the origin item's report. Callers must render a
    /// placeholder in that case rather than dropping the row.
    func originItem(in context: ModelContext) -> FieldReportItem? {
        let targetID = originItemID
        var descriptor = FetchDescriptor<FieldReportItem>(
            predicate: #Predicate { $0.id == targetID }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}
