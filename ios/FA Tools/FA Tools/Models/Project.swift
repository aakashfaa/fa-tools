//
//  Project.swift
//  FA Tools
//
//  Local source of truth (SwiftData). `id` is client-generated and reused as
//  the primary key on the Supabase `projects` row once synced - this doubles
//  as the idempotency key so a retried sync never double-inserts.
//

import Foundation
import SwiftData

@Model
final class Project {
    @Attribute(.unique) var id: UUID
    var name: String
    var number: String?
    var clientName: String?
    var location: String?
    var levels: [String]
    /// Letter prefix for this project's auto-assigned report numbers (e.g.
    /// "ABC" -> ABC001, ABC002...). Inline default is required, not just the
    /// init parameter default below - SwiftData's automatic lightweight
    /// migration needs a literal default on the property itself to backfill
    /// this column on Project rows that already exist on disk from before
    /// this field existed, or opening an existing store throws and
    /// AppModelContainer.make()'s fatalError() takes the whole app down at
    /// launch (this exact mistake already happened once this session with a
    /// FieldReport field - not repeating it).
    var reportNumberPrefix: String = "F"
    /// True once this project is known to exist as a row on the server - set by
    /// a successful push, or by seeing it come back in a pull. Deliberately
    /// separate from `syncStatus`: a project whose *update* is rejected (only
    /// its owner may UPDATE `projects` under RLS) goes to `.failed` and stays
    /// there forever, but the row still exists, so its reports are still safe
    /// to insert. Keying the child-push guards off `syncStatus` instead meant
    /// one rejected project update permanently stopped every report in that
    /// project from ever reaching the server - see SyncService.pushPendingReports.
    /// Inline default required for SwiftData's lightweight migration, same as
    /// `reportNumberPrefix` above.
    var existsRemotely: Bool = false
    var createdByUserID: UUID?
    var createdAt: Date
    var updatedAt: Date
    var syncStatusRaw: String

    @Relationship(deleteRule: .cascade, inverse: \FieldReport.project)
    var reports: [FieldReport] = []

    @Relationship(deleteRule: .cascade, inverse: \ProjectFloorPlan.project)
    var floorPlans: [ProjectFloorPlan] = []

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        name: String,
        number: String? = nil,
        clientName: String? = nil,
        location: String? = nil,
        levels: [String] = [],
        reportNumberPrefix: String = "F",
        createdByUserID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.clientName = clientName
        self.location = location
        self.levels = levels
        self.reportNumberPrefix = reportNumberPrefix
        self.createdByUserID = createdByUserID
        self.createdAt = .now
        self.updatedAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }
}
