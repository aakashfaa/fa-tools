//
//  ProjectFloorPlan.swift
//  FA Tools
//
//  One calibrated floor plan image per (project, level). Lifecycle mirrors
//  FieldReportItemPhoto: a raw source file (the uploaded PDF/PNG) and a
//  rasterized display image are each written locally first (localSourceFileName /
//  localRenderedImageFileName), then opportunistically uploaded to Supabase
//  Storage (sourcePath / renderedImagePath) - see FloorPlanStorageService and
//  SyncService. `calibratedAt` stays nil until the user completes the
//  gesture-based calibration in FloorPlanCalibrationView; until then the plan
//  is uploaded/visible but not usable for GPS-assisted pin placement.
//
//  Unlike FieldReport/FieldReportItem, this table has no server-assigned
//  numeric field - `unique(project_id, level_name)` makes this an
//  upsert-in-place "current calibration state" row per level, not an
//  append-only log, so there's no created_at column to track.
//

import Foundation
import SwiftData

enum FloorPlanSourceType: String, Codable {
    case pdf
    case image
}

@Model
final class ProjectFloorPlan {
    @Attribute(.unique) var id: UUID
    var project: Project?
    var levelName: String
    var sourceTypeRaw: String

    /// Only meaningful when sourceTypeRaw == "pdf": the 1-based page the user selected.
    var selectedPage: Int?

    /// Filename within FloorPlanStorageService's local directory for the raw
    /// uploaded source file (original PDF or image). Nil once purged.
    var localSourceFileName: String?
    /// Path within the `field-report-assets` Supabase Storage bucket, set once uploaded.
    var sourcePath: String?

    /// Filename within FloorPlanStorageService's local directory for the
    /// rasterized PNG that's actually displayed/overlaid on the map.
    var localRenderedImageFileName: String?
    /// Path within the `field-report-assets` Supabase Storage bucket, set once uploaded.
    var renderedImagePath: String?

    var imageWidthPx: Double?
    var imageHeightPx: Double?

    /// GPS coordinate of the rendered image's center pixel. Nil until calibrated.
    var centerLat: Double?
    var centerLng: Double?
    /// Scale of the calibration: real-world meters represented by one pixel
    /// of the rendered image, measured at centerLat/centerLng.
    var metersPerPixel: Double?
    /// Clockwise rotation (degrees) applied to the rendered image (as rasterized,
    /// "up" = row 0) to align it with true north. See FloorPlanGeoreferencingService.
    var rotationDegrees: Double
    /// Nil until the user completes gesture calibration and taps "Lock In Alignment".
    var calibratedAt: Date?

    var updatedByUserID: UUID?
    var updatedAt: Date
    var syncStatusRaw: String

    var sourceType: FloorPlanSourceType {
        get { FloorPlanSourceType(rawValue: sourceTypeRaw) ?? .image }
        set { sourceTypeRaw = newValue.rawValue }
    }

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    var isCalibrated: Bool {
        calibratedAt != nil && centerLat != nil && centerLng != nil && metersPerPixel != nil
    }

    init(
        id: UUID = UUID(),
        project: Project?,
        levelName: String,
        sourceType: FloorPlanSourceType,
        updatedByUserID: UUID? = nil
    ) {
        self.id = id
        self.project = project
        self.levelName = levelName
        self.sourceTypeRaw = sourceType.rawValue
        self.rotationDegrees = 0
        self.updatedByUserID = updatedByUserID
        self.updatedAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }
}
