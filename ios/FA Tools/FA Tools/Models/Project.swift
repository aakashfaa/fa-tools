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
        createdByUserID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.clientName = clientName
        self.location = location
        self.levels = levels
        self.createdByUserID = createdByUserID
        self.createdAt = .now
        self.updatedAt = .now
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }
}
