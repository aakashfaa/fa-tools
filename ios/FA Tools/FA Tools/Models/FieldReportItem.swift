//
//  FieldReportItem.swift
//  FA Tools
//
//  One line item in a field report. `itemNumber` mirrors `FieldReport.reportNumber`
//  in staying nil until sync assigns it. `statusRaw`/`carriedFromItemID` support
//  the "Open Items from Prior Site Visits" carry-forward flow.
//

import Foundation
import SwiftData

@Model
final class FieldReportItem {
    @Attribute(.unique) var id: UUID
    var report: FieldReport?
    var itemNumber: Int?
    var localSequenceNumber: Int
    var levelName: String?
    var title: String
    var locationDetail: String?
    var itemDescription: String?
    var sortOrder: Int
    var statusRaw: String?
    var carriedFromItemID: UUID?
    var createdByUserID: UUID
    var createdAt: Date
    var updatedAt: Date
    var syncStatusRaw: String

    @Relationship(deleteRule: .cascade, inverse: \FieldReportItemPhoto.item)
    var photos: [FieldReportItemPhoto] = []

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    var status: ItemStatus? {
        get { statusRaw.flatMap(ItemStatus.init(rawValue:)) }
        set { statusRaw = newValue?.rawValue }
    }

    /// "{report#}-NN" as shown on the printed report.
    ///
    /// NN is *positional*: this item's 1-based place in its own report's
    /// `sortedItems`. Dragging items into a new order therefore renumbers what
    /// is printed, so an export can never again list items in the on-screen
    /// order under their original creation-order numbers.
    ///
    /// `itemNumber` is deliberately not read here. It stays exactly what it has
    /// always been - the server-allocated key SyncService uses to decide INSERT
    /// vs UPDATE (and to gate photo upload) - it simply is no longer a *display*
    /// value.
    ///
    /// `reportDisplayNumber` is passed in rather than read off `report` because
    /// an item cited by a later report prints against its ORIGIN report's number
    /// (see DocxTemplateBuilder / ReportPreviewView, which pass
    /// `item.report?.displayNumber`). The position half always comes from the
    /// item's own report, so a cited 003-05 keeps reading 003-05.
    func displayNumber(reportDisplayNumber: String) -> String {
        if let positionInReport {
            return "\(reportDisplayNumber)-\(String(format: "%02d", positionInReport))"
        }
        return "\(reportDisplayNumber)-#\(localSequenceNumber)"
    }

    /// 1-based position in the owning report's ordering, or nil when there is no
    /// owning report (or, impossibly, this item isn't in its own report's list) -
    /// in which case `displayNumber` falls back to the provisional local form
    /// rather than printing a wrong number. `sortedItems` owns the comparator;
    /// identity is by `id`, never object equality.
    private var positionInReport: Int? {
        guard let report else { return nil }
        guard let index = report.sortedItems.firstIndex(where: { $0.id == id }) else { return nil }
        return index + 1
    }

    func photos(in slot: PhotoSlot) -> [FieldReportItemPhoto] {
        photos
            .filter { $0.slot == slot }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    init(
        id: UUID = UUID(),
        report: FieldReport?,
        localSequenceNumber: Int,
        levelName: String? = nil,
        title: String = "",
        locationDetail: String? = nil,
        itemDescription: String? = nil,
        sortOrder: Int = 0,
        status: ItemStatus? = nil,
        carriedFromItemID: UUID? = nil,
        createdByUserID: UUID
    ) {
        self.id = id
        self.report = report
        self.localSequenceNumber = localSequenceNumber
        self.levelName = levelName
        self.title = title
        self.locationDetail = locationDetail
        self.itemDescription = itemDescription
        self.sortOrder = sortOrder
        self.statusRaw = status?.rawValue
        self.carriedFromItemID = carriedFromItemID
        self.createdByUserID = createdByUserID
        self.createdAt = .now
        self.updatedAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }
}
