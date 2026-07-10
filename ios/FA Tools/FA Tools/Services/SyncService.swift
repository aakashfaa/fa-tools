//
//  SyncService.swift
//  FA Tools
//
//  Offline-first outbox sync: SwiftData is the app's real source of truth
//  (see plan). This pushes locally-pending records up to Supabase whenever
//  connectivity is available, in dependency order (project -> report -> item
//  -> photo), and pulls down remote rows the device doesn't have yet. This is
//  a straightforward queue pattern, not a general CRDT merge engine - correct
//  because one field employee owns capturing a given report at a time.
//
//  Nothing here ever blocks the UI: every entry point is best-effort and
//  failures just leave records in `.failed`/`.pending` for the next pass.
//

import Foundation
import Network
import Supabase
import SwiftData

@MainActor
final class SyncService {
    static let shared = SyncService()

    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.faainc.FA-Tools.syncmonitor")
    private(set) var isOnline = false
    private var modelContext: ModelContext?
    private var syncTask: Task<Void, Never>?

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let wasOffline = !self.isOnline
                self.isOnline = path.status == .satisfied
                if self.isOnline && wasOffline {
                    self.triggerSync()
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        triggerSync()
    }

    /// Best-effort. Call after any local mutation; it's a cheap no-op when offline.
    func triggerSync() {
        guard isOnline, AuthService.shared.currentUserID != nil, modelContext != nil else { return }
        syncTask?.cancel()
        syncTask = Task { await runSync() }
    }

    private func runSync() async {
        guard let modelContext else { return }
        do {
            try await pushPendingProjects(modelContext: modelContext)
            try await pushPendingFloorPlans(modelContext: modelContext)
            try await pushPendingReports(modelContext: modelContext)
            try await pushPendingItems(modelContext: modelContext)
            try await pushPendingPhotos(modelContext: modelContext)
            try await pullRemoteData(modelContext: modelContext)
            purgeEligibleLocalPhotos(modelContext: modelContext)
        } catch {
            print("SyncService: sync pass failed: \(error)")
        }
    }

    // MARK: - Push

    private func pushPendingProjects(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<Project>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let projects = try modelContext.fetch(descriptor)
        guard !projects.isEmpty else { return }
        for project in projects {
            project.syncStatus = .syncing
            do {
                let dto = ProjectDTO(
                    id: project.id,
                    name: project.name,
                    number: project.number,
                    clientName: project.clientName,
                    location: project.location,
                    levels: project.levels,
                    createdBy: project.createdByUserID
                )
                try await SupabaseManager.client
                    .from("projects")
                    .upsert(dto, onConflict: "id")
                    .execute()
                project.syncStatus = .synced
            } catch {
                project.syncStatus = .failed
                print("SyncService: failed to push project \(project.id): \(error)")
            }
        }
        try modelContext.save()
    }

    /// Floor plans depend only on their project having synced (no report/item
    /// chain). Two files may need uploading before the row itself can be
    /// upserted: the raw source (PDF/image) and the rasterized display PNG -
    /// mirrors pushPendingPhotos's "upload if not yet uploaded" step, just twice.
    private func pushPendingFloorPlans(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<ProjectFloorPlan>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let floorPlans = try modelContext.fetch(descriptor)
        guard !floorPlans.isEmpty else { return }
        for floorPlan in floorPlans {
            guard let project = floorPlan.project, project.syncStatus == .synced else { continue }
            floorPlan.syncStatus = .syncing
            do {
                var sourcePath = floorPlan.sourcePath
                if sourcePath == nil, let localFileName = floorPlan.localSourceFileName {
                    let data = try FloorPlanStorageService.data(for: localFileName)
                    let ext = (localFileName as NSString).pathExtension.isEmpty ? "dat" : (localFileName as NSString).pathExtension
                    let contentType = floorPlan.sourceType == .pdf ? "application/pdf" : "image/png"
                    let path = "\(project.id.uuidString)/floorplans/\(floorPlan.id.uuidString)/source.\(ext)"
                    try await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .upload(path: path, file: data, options: FileOptions(contentType: contentType))
                    sourcePath = path
                    floorPlan.sourcePath = path
                }

                var renderedPath = floorPlan.renderedImagePath
                if renderedPath == nil, let localFileName = floorPlan.localRenderedImageFileName {
                    let data = try FloorPlanStorageService.data(for: localFileName)
                    let path = "\(project.id.uuidString)/floorplans/\(floorPlan.id.uuidString)/rendered.png"
                    try await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .upload(path: path, file: data, options: FileOptions(contentType: "image/png"))
                    renderedPath = path
                    floorPlan.renderedImagePath = path
                }

                guard let finalSourcePath = sourcePath else {
                    // source_path is NOT NULL on the server - can't upsert without it.
                    floorPlan.syncStatus = .failed
                    continue
                }

                let dto = ProjectFloorPlanDTO(
                    id: floorPlan.id,
                    projectId: project.id,
                    levelName: floorPlan.levelName,
                    sourcePath: finalSourcePath,
                    sourceType: floorPlan.sourceTypeRaw,
                    selectedPage: floorPlan.selectedPage,
                    renderedImagePath: renderedPath,
                    imageWidthPx: floorPlan.imageWidthPx,
                    imageHeightPx: floorPlan.imageHeightPx,
                    centerLat: floorPlan.centerLat,
                    centerLng: floorPlan.centerLng,
                    metersPerPixel: floorPlan.metersPerPixel,
                    rotationDegrees: floorPlan.rotationDegrees,
                    calibratedAt: floorPlan.calibratedAt,
                    updatedBy: floorPlan.updatedByUserID
                )
                try await SupabaseManager.client
                    .from("project_floor_plans")
                    .upsert(dto, onConflict: "id")
                    .execute()
                floorPlan.syncStatus = .synced
            } catch {
                floorPlan.syncStatus = .failed
                print("SyncService: failed to push floor plan \(floorPlan.id): \(error)")
            }
        }
        try modelContext.save()
    }

    private func pushPendingReports(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<FieldReport>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let reports = try modelContext.fetch(descriptor)
        guard !reports.isEmpty else { return }
        for report in reports {
            guard let project = report.project, project.syncStatus == .synced else { continue }
            report.syncStatus = .syncing
            do {
                let dto = FieldReportInsertDTO(
                    id: report.id,
                    projectId: project.id,
                    reportDate: DateOnly.string(from: report.reportDate),
                    title: report.title,
                    reporterId: report.reporterUserID,
                    weatherSummary: report.weatherSummary,
                    startTime: report.startTime,
                    generalNotes: report.generalNotes,
                    copies: report.copies,
                    status: report.statusRaw
                )
                let row: FieldReportRowDTO = try await SupabaseManager.client
                    .from("field_reports")
                    .upsert(dto, onConflict: "id")
                    .select()
                    .single()
                    .execute()
                    .value
                report.reportNumber = row.reportNumber
                report.syncStatus = .synced
            } catch {
                report.syncStatus = .failed
                print("SyncService: failed to push report \(report.id): \(error)")
            }
        }
        try modelContext.save()
    }

    private func pushPendingItems(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<FieldReportItem>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let items = try modelContext.fetch(descriptor)
        guard !items.isEmpty else { return }
        for item in items {
            guard let report = item.report, report.syncStatus == .synced else { continue }
            item.syncStatus = .syncing
            do {
                let dto = FieldReportItemInsertDTO(
                    id: item.id,
                    reportId: report.id,
                    levelName: item.levelName,
                    title: item.title,
                    locationDetail: item.locationDetail,
                    description: item.itemDescription,
                    sortOrder: item.sortOrder,
                    status: item.statusRaw,
                    carriedFromItemId: item.carriedFromItemID,
                    createdBy: item.createdByUserID
                )
                let row: FieldReportItemRowDTO = try await SupabaseManager.client
                    .from("field_report_items")
                    .upsert(dto, onConflict: "id")
                    .select()
                    .single()
                    .execute()
                    .value
                item.itemNumber = row.itemNumber
                item.syncStatus = .synced
            } catch {
                item.syncStatus = .failed
                print("SyncService: failed to push item \(item.id): \(error)")
            }
        }
        try modelContext.save()
    }

    private func pushPendingPhotos(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<FieldReportItemPhoto>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let photos = try modelContext.fetch(descriptor)
        guard !photos.isEmpty else { return }
        for photo in photos {
            guard let item = photo.item, item.syncStatus == .synced else { continue }
            photo.syncStatus = .syncing
            do {
                var storagePath = photo.storagePath
                if storagePath == nil, let localFileName = photo.localFileName {
                    let data = try PhotoStorageService.data(for: localFileName)
                    let projectID = item.report?.project?.id.uuidString ?? "unassigned"
                    let path = "\(projectID)/\(item.id.uuidString)/\(photo.id.uuidString).jpg"
                    try await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .upload(path: path, file: data, options: FileOptions(contentType: "image/jpeg"))
                    storagePath = path
                    photo.storagePath = path
                    photo.uploadedAt = .now
                }
                guard let finalPath = storagePath else {
                    photo.syncStatus = .failed
                    continue
                }
                let dto = FieldReportItemPhotoInsertDTO(
                    id: photo.id,
                    itemId: item.id,
                    slot: photo.slotRaw,
                    storagePath: finalPath,
                    sortOrder: photo.sortOrder,
                    gpsLat: photo.gpsLat,
                    gpsLng: photo.gpsLng,
                    floorLevel: photo.floorLevel,
                    floorX: photo.floorX,
                    floorY: photo.floorY,
                    createdBy: photo.createdByUserID
                )
                try await SupabaseManager.client
                    .from("field_report_item_photos")
                    .upsert(dto, onConflict: "id")
                    .execute()
                photo.syncStatus = .synced
            } catch {
                photo.syncStatus = .failed
                print("SyncService: failed to push photo \(photo.id): \(error)")
            }
        }
        try modelContext.save()
    }

    // MARK: - Pull

    private func pullRemoteData(modelContext: ModelContext) async throws {
        // Projects
        let remoteProjects: [ProjectDTO] = try await SupabaseManager.client
            .from("projects")
            .select()
            .execute()
            .value
        let existingProjectIDs = Set(try modelContext.fetch(FetchDescriptor<Project>()).map(\.id))
        for row in remoteProjects where !existingProjectIDs.contains(row.id) {
            let project = Project(
                id: row.id,
                name: row.name,
                number: row.number,
                clientName: row.clientName,
                location: row.location,
                levels: row.levels,
                createdByUserID: row.createdBy
            )
            project.syncStatus = .synced
            modelContext.insert(project)
        }
        try modelContext.save()

        // Floor plans (depend only on project, so pulled right after projects)
        let remoteFloorPlans: [ProjectFloorPlanRowDTO] = try await SupabaseManager.client
            .from("project_floor_plans")
            .select()
            .execute()
            .value
        let existingFloorPlanIDs = Set(try modelContext.fetch(FetchDescriptor<ProjectFloorPlan>()).map(\.id))
        let projectsForFloorPlansByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<Project>()).map { ($0.id, $0) }
        )
        for row in remoteFloorPlans where !existingFloorPlanIDs.contains(row.id) {
            guard let project = projectsForFloorPlansByID[row.projectId] else { continue }
            let floorPlan = ProjectFloorPlan(
                id: row.id,
                project: project,
                levelName: row.levelName,
                sourceType: FloorPlanSourceType(rawValue: row.sourceType) ?? .image,
                updatedByUserID: row.updatedBy
            )
            floorPlan.selectedPage = row.selectedPage
            floorPlan.sourcePath = row.sourcePath
            floorPlan.renderedImagePath = row.renderedImagePath
            floorPlan.imageWidthPx = row.imageWidthPx
            floorPlan.imageHeightPx = row.imageHeightPx
            floorPlan.centerLat = row.centerLat
            floorPlan.centerLng = row.centerLng
            floorPlan.metersPerPixel = row.metersPerPixel
            floorPlan.rotationDegrees = row.rotationDegrees
            floorPlan.calibratedAt = row.calibratedAt
            floorPlan.updatedAt = row.updatedAt
            floorPlan.syncStatus = .synced
            modelContext.insert(floorPlan)
        }
        try modelContext.save()

        // Reports
        let remoteReports: [FieldReportRowDTO] = try await SupabaseManager.client
            .from("field_reports")
            .select()
            .execute()
            .value
        let existingReportIDs = Set(try modelContext.fetch(FetchDescriptor<FieldReport>()).map(\.id))
        let projectsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<Project>()).map { ($0.id, $0) }
        )
        let currentUserID = AuthService.shared.currentUserID
        let currentUserName = AuthService.shared.currentUserFullName ?? ""
        for row in remoteReports where !existingReportIDs.contains(row.id) {
            guard let project = projectsByID[row.projectId] else { continue }
            let report = FieldReport(
                id: row.id,
                project: project,
                localSequenceNumber: row.reportNumber ?? 0,
                reportDate: DateOnly.date(from: row.reportDate),
                title: row.title,
                reporterUserID: row.reporterId,
                reporterName: row.reporterId == currentUserID ? currentUserName : "",
                weatherSummary: row.weatherSummary,
                startTime: row.startTime,
                generalNotes: row.generalNotes,
                copies: row.copies
            )
            report.reportNumber = row.reportNumber
            report.statusRaw = row.status
            report.syncStatus = .synced
            modelContext.insert(report)
        }
        try modelContext.save()

        // Items
        let remoteItems: [FieldReportItemRowDTO] = try await SupabaseManager.client
            .from("field_report_items")
            .select()
            .execute()
            .value
        let existingItemIDs = Set(try modelContext.fetch(FetchDescriptor<FieldReportItem>()).map(\.id))
        let reportsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<FieldReport>()).map { ($0.id, $0) }
        )
        for row in remoteItems where !existingItemIDs.contains(row.id) {
            guard let report = reportsByID[row.reportId] else { continue }
            let item = FieldReportItem(
                id: row.id,
                report: report,
                localSequenceNumber: row.itemNumber ?? 0,
                levelName: row.levelName,
                title: row.title,
                locationDetail: row.locationDetail,
                itemDescription: row.description,
                sortOrder: row.sortOrder,
                status: row.status.flatMap(ItemStatus.init(rawValue:)),
                carriedFromItemID: row.carriedFromItemId,
                createdByUserID: row.createdBy
            )
            item.itemNumber = row.itemNumber
            item.syncStatus = .synced
            modelContext.insert(item)
        }
        try modelContext.save()
    }

    // MARK: - Local cleanup

    private func purgeEligibleLocalPhotos(modelContext: ModelContext, retentionDays: Int = 7) {
        guard let photos = try? modelContext.fetch(FetchDescriptor<FieldReportItemPhoto>()) else { return }
        let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: .now)
        for photo in photos {
            guard let localFileName = photo.localFileName else { continue }
            let expired: Bool
            if let uploadedAt = photo.uploadedAt, let cutoff {
                expired = uploadedAt < cutoff
            } else {
                expired = false
            }
            if photo.isEligibleForLocalCleanup || expired {
                PhotoStorageService.delete(fileName: localFileName)
                photo.localFileName = nil
            }
        }
        try? modelContext.save()
    }
}
