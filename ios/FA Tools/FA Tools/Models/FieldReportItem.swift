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

    /// "{report#}-NN" as shown on the printed report; provisional until synced.
    func displayNumber(reportDisplayNumber: String) -> String {
        if let itemNumber {
            return "\(reportDisplayNumber)-\(String(format: "%02d", itemNumber))"
        }
        return "\(reportDisplayNumber)-#\(localSequenceNumber)"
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
