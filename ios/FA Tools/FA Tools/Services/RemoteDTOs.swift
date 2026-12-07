//
//  RemoteDTOs.swift
//  FA Tools
//
//  Codable wire types for the Supabase `public` schema. Column names use
//  snake_case CodingKeys to match Postgres exactly. Insert/upsert DTOs omit
//  server-assigned columns (report_number, item_number) entirely so the
//  BEFORE INSERT triggers assign them; "RowDTO" types are used to read rows
//  (including those server-assigned values) back after a mutation, or when
//  pulling remote data down.
//

import Foundation

enum DateOnly {
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func string(from date: Date) -> String { formatter.string(from: date) }
    static func date(from string: String) -> Date { formatter.date(from: string) ?? .now }
}

// MARK: - Project

struct ProjectDTO: Codable {
    var id: UUID
    var name: String
    var number: String?
    var clientName: String?
    var location: String?
    var levels: [String]
    var reportNumberPrefix: String
    var createdBy: UUID?

    enum CodingKeys: String, CodingKey {
        case id, name, number, levels
        case clientName = "client_name"
        case location
        case reportNumberPrefix = "report_number_prefix"
        case createdBy = "created_by"
    }
}

// MARK: - Field Report

struct FieldReportInsertDTO: Codable {
    var id: UUID
    var projectId: UUID
    /// Nil lets the server's `assign_report_number` trigger assign the next
    /// number; non-nil (set when the user manually numbers a report before
    /// it's ever synced) is sent through so the trigger leaves it alone.
    var reportNumber: Int?
    var reportDate: String
    var title: String
    var reporterId: UUID
    var weatherSummary: String?
    var startTime: Date
    var generalNotes: String?
    var copies: String?
    var includeGeneralNotes: Bool
    var includeLocationPhotos: Bool
    var includeFloorReferences: Bool
    var photoSize: String?
    var displayNumberOverride: String?
    var status: String

    enum CodingKeys: String, CodingKey {
        case id
        case projectId = "project_id"
        case reportNumber = "report_number"
        case reportDate = "report_date"
        case title
        case reporterId = "reporter_id"
        case weatherSummary = "weather_summary"
        case startTime = "start_time"
        case generalNotes = "general_notes"
        case copies
        case includeGeneralNotes = "include_general_notes"
        case includeLocationPhotos = "include_location_photos"
        case includeFloorReferences = "include_floor_references"
        case photoSize = "photo_size"
        case displayNumberOverride = "display_number_override"
        case status
    }
}

struct FieldReportRowDTO: Codable {
    var id: UUID
    var projectId: UUID
    var reportNumber: Int?
    var reportDate: String
    var title: String
    var reporterId: UUID
    var weatherSummary: String?
    var startTime: Date
    var generalNotes: String?
    var copies: String?
    var includeGeneralNotes: Bool
    var includeLocationPhotos: Bool
    var includeFloorReferences: Bool
    var photoSize: String?
    var displayNumberOverride: String?
    var status: String

    enum CodingKeys: String, CodingKey {
        case id
        case projectId = "project_id"
        case reportNumber = "report_number"
        case reportDate = "report_date"
        case title
        case reporterId = "reporter_id"
        case weatherSummary = "weather_summary"
        case startTime = "start_time"
        case generalNotes = "general_notes"
        case copies
        case includeGeneralNotes = "include_general_notes"
        case includeLocationPhotos = "include_location_photos"
        case includeFloorReferences = "include_floor_references"
        case photoSize = "photo_size"
        case displayNumberOverride = "display_number_override"
        case status
    }
}

// MARK: - Field Report Item

struct FieldReportItemInsertDTO: Codable {
    var id: UUID
    var reportId: UUID
    var levelName: String?
    var title: String
    var locationDetail: String?
    var description: String?
    var sortOrder: Int
    var status: String?
    var carriedFromItemId: UUID?
    var createdBy: UUID

    enum CodingKeys: String, CodingKey {
        case id
        case reportId = "report_id"
        case levelName = "level_name"
        case title
        case locationDetail = "location_detail"
        case description
        case sortOrder = "sort_order"
        case status
        case carriedFromItemId = "carried_from_item_id"
        case createdBy = "created_by"
    }
}

struct FieldReportItemRowDTO: Codable {
    var id: UUID
    var reportId: UUID
    var itemNumber: Int?
    var levelName: String?
    var title: String
    var locationDetail: String?
    var description: String?
    var sortOrder: Int
    var status: String?
    var carriedFromItemId: UUID?
    var createdBy: UUID

    enum CodingKeys: String, CodingKey {
        case id
        case reportId = "report_id"
        case itemNumber = "item_number"
        case levelName = "level_name"
        case title
        case locationDetail = "location_detail"
        case description
        case sortOrder = "sort_order"
        case status
        case carriedFromItemId = "carried_from_item_id"
        case createdBy = "created_by"
    }
}

// MARK: - Field Report Item Photo

struct FieldReportItemPhotoInsertDTO: Codable {
    var id: UUID
    var itemId: UUID
    var slot: String
    var storagePath: String
    var sortOrder: Int
    var gpsLat: Double?
    var gpsLng: Double?
    var floorLevel: String?
    var floorX: Double?
    var floorY: Double?
    var createdBy: UUID

    enum CodingKeys: String, CodingKey {
        case id
        case itemId = "item_id"
        case slot
        case storagePath = "storage_path"
        case sortOrder = "sort_order"
        case gpsLat = "gps_lat"
        case gpsLng = "gps_lng"
        case floorLevel = "floor_level"
        case floorX = "floor_x"
        case floorY = "floor_y"
        case createdBy = "created_by"
    }
}

/// Pull payload for `field_report_item_photos`. Kept separate from the insert
/// DTO (whose shape it mirrors) so the pull can tolerate columns the push
/// never sends and so a later server-side column doesn't silently start being
/// written back. `created_by` is NOT NULL server-side.
struct FieldReportItemPhotoRowDTO: Codable, Identifiable {
    var id: UUID
    var itemId: UUID
    var slot: String
    var storagePath: String
    var sortOrder: Int
    var gpsLat: Double?
    var gpsLng: Double?
    var floorLevel: String?
    var floorX: Double?
    var floorY: Double?
    var createdBy: UUID
    var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case itemId = "item_id"
        case slot
        case storagePath = "storage_path"
        case sortOrder = "sort_order"
        case gpsLat = "gps_lat"
        case gpsLng = "gps_lng"
        case floorLevel = "floor_level"
        case floorX = "floor_x"
        case floorY = "floor_y"
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

// MARK: - Field Report Item Reference

/// Both the push/upsert payload and the pull payload - unlike field_reports /
/// field_report_items there's no trigger-assigned column to read back, so no
/// Insert/Row split is needed. `created_at` is omitted entirely: it's NOT NULL
/// DEFAULT now() server-side (Postgrest applies the default for any column
/// absent from the payload) and nothing in the app displays it - the row's
/// user-visible date comes from the *origin item*, not the reference.
/// `item_id` is the wire name for the local model's `originItemID`.
struct FieldReportItemReferenceDTO: Codable {
    var id: UUID
    var reportId: UUID
    var itemId: UUID
    var note: String?
    var sortOrder: Int
    var createdBy: UUID

    enum CodingKeys: String, CodingKey {
        case id
        case reportId = "report_id"
        case itemId = "item_id"
        case note
        case sortOrder = "sort_order"
        case createdBy = "created_by"
    }
}

// MARK: - Project Floor Plan

/// Push/upsert payload. Omits `updated_at` (DB default `now()`, kept fresh by
/// the same convention as ProjectDTO/FieldReportInsertDTO - this schema has no
/// trigger-assigned numeric column, so there's no split "server can't know
/// this yet" field the way report_number/item_number work).
struct ProjectFloorPlanDTO: Codable {
    var id: UUID
    var projectId: UUID
    var levelName: String
    var sourcePath: String
    var sourceType: String
    var selectedPage: Int?
    var renderedImagePath: String?
    var imageWidthPx: Double?
    var imageHeightPx: Double?
    var centerLat: Double?
    var centerLng: Double?
    var metersPerPixel: Double?
    var rotationDegrees: Double
    var calibratedAt: Date?
    var updatedBy: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case projectId = "project_id"
        case levelName = "level_name"
        case sourcePath = "source_path"
        case sourceType = "source_type"
        case selectedPage = "selected_page"
        case renderedImagePath = "rendered_image_path"
        case imageWidthPx = "image_width_px"
        case imageHeightPx = "image_height_px"
        case centerLat = "center_lat"
        case centerLng = "center_lng"
        case metersPerPixel = "meters_per_pixel"
        case rotationDegrees = "rotation_degrees"
        case calibratedAt = "calibrated_at"
        case updatedBy = "updated_by"
    }
}

// MARK: - Project Members

/// Nested `profiles` object joined via Supabase's embedded-resource select
/// syntax (`profiles:user_id(email, full_name)`). Nil for a still-pending
/// invite where `user_id` hasn't resolved to a real account yet.
struct ProjectMemberProfileDTO: Codable {
    var email: String
    var fullName: String?

    enum CodingKeys: String, CodingKey {
        case email
        case fullName = "full_name"
    }
}

struct ProjectMemberRowDTO: Codable {
    var id: UUID
    var userId: UUID?
    var invitedEmail: String?
    var role: String
    var status: String
    var profile: ProjectMemberProfileDTO?

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case invitedEmail = "invited_email"
        case role
        case status
        case profile = "profiles"
    }
}

/// Read-back / pull payload - includes server-managed `updated_at`.
struct ProjectFloorPlanRowDTO: Codable {
    var id: UUID
    var projectId: UUID
    var levelName: String
    var sourcePath: String
    var sourceType: String
    var selectedPage: Int?
    var renderedImagePath: String?
    var imageWidthPx: Double?
    var imageHeightPx: Double?
    var centerLat: Double?
    var centerLng: Double?
    var metersPerPixel: Double?
    var rotationDegrees: Double
    var calibratedAt: Date?
    var updatedBy: UUID?
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case projectId = "project_id"
        case levelName = "level_name"
        case sourcePath = "source_path"
        case sourceType = "source_type"
        case selectedPage = "selected_page"
        case renderedImagePath = "rendered_image_path"
        case imageWidthPx = "image_width_px"
        case imageHeightPx = "image_height_px"
        case centerLat = "center_lat"
        case centerLng = "center_lng"
        case metersPerPixel = "meters_per_pixel"
        case rotationDegrees = "rotation_degrees"
        case calibratedAt = "calibrated_at"
        case updatedBy = "updated_by"
        case updatedAt = "updated_at"
    }
}
