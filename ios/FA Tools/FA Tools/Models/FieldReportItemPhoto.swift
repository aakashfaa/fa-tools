//
//  FieldReportItemPhoto.swift
//  FA Tools
//
//  Photo lifecycle: captured -> written locally (localFileName) -> uploaded to
//  Supabase Storage opportunistically (storagePath + uploadedAt set) -> local
//  file purged once uploaded AND embedded in a generated .docx (or after a
//  time-based fallback). See PhotoStorageService and SyncService.
//

import Foundation
import SwiftData

@Model
final class FieldReportItemPhoto {
    @Attribute(.unique) var id: UUID
    var item: FieldReportItem?
    var slotRaw: String
    var sortOrder: Int

    /// Filename within PhotoStorageService's local directory. Nil once the
    /// local copy has been purged after a successful, embedded upload.
    var localFileName: String?
    /// Path within the `field-report-assets` Supabase Storage bucket, set once uploaded.
    var storagePath: String?
    var uploadedAt: Date?
    var embeddedInExportAt: Date?

    var gpsLat: Double?
    var gpsLng: Double?
    var floorLevel: String?
    var floorX: Double?
    var floorY: Double?

    var createdByUserID: UUID
    var createdAt: Date
    var syncStatusRaw: String

    var slot: PhotoSlot {
        get { PhotoSlot(rawValue: slotRaw) ?? .location }
        set { slotRaw = newValue.rawValue }
    }

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    /// Safe to purge the local file: it's durably uploaded and has already
    /// been baked into at least one exported document.
    var isEligibleForLocalCleanup: Bool {
        uploadedAt != nil && embeddedInExportAt != nil
    }

    init(
        id: UUID = UUID(),
        item: FieldReportItem?,
        slot: PhotoSlot,
        sortOrder: Int = 0,
        localFileName: String?,
        gpsLat: Double? = nil,
        gpsLng: Double? = nil,
        createdByUserID: UUID
    ) {
        self.id = id
        self.item = item
        self.slotRaw = slot.rawValue
        self.sortOrder = sortOrder
        self.localFileName = localFileName
        self.gpsLat = gpsLat
        self.gpsLng = gpsLng
        self.createdByUserID = createdByUserID
        self.createdAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }
}
