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
    /// Set when `triggerSync()` fires while a pass is already running - see
    /// there for why a second pass is queued instead of cancelling the first.
    private var needsAnotherPass = false

    private static let lastSignedInUserKey = "SyncService.lastSignedInUserID"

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
    ///
    /// A pass already in flight is never cancelled. Every keystroke in
    /// ReportDetailView goes through `touch()` -> `triggerSync()`, so cancelling
    /// meant a report upsert that was mid-request got torn down, surfaced in
    /// `pushPendingReports`'s `catch` as an ordinary failure, and parked the
    /// report in `.failed` - which the detail screen renders as a red warning on
    /// the report number - while the server had accepted (or was about to
    /// accept) the very same write. Coalescing instead: remember that another
    /// pass is owed and run it when this one finishes.
    func triggerSync() {
        guard isOnline, AuthService.shared.currentUserID != nil, modelContext != nil else { return }
        guard syncTask == nil else {
            needsAnotherPass = true
            return
        }
        syncTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.needsAnotherPass = false
                await self.runSync()
            } while self.needsAnotherPass
            self.syncTask = nil
        }
    }

    /// SwiftData outlives a log-out, so signing a *different* account into the
    /// same device used to leave the previous user's projects and reports on
    /// screen, looking editable. They are not: the server scopes writes to
    /// project members, so every push of an inherited row is rejected forever -
    /// and worse, a brand-new account could open one of those inherited
    /// projects, create a report in it, and take a number out of a project it
    /// has no access to. Clearing once, at the moment the account changes, is
    /// the only point where that can be caught before the user acts.
    ///
    /// A first run (nothing recorded yet) only records the current account - it
    /// must never wipe the data of the user who was already signed in when this
    /// shipped.
    func discardLocalDataIfAccountChanged(modelContext: ModelContext) {
        guard let userID = AuthService.shared.currentUserID else { return }
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.lastSignedInUserKey)
        defaults.set(userID.uuidString, forKey: Self.lastSignedInUserKey)
        guard let previous, previous != userID.uuidString else { return }

        // Rows cascade, but the files they point at don't - same cleanup the
        // per-photo and per-report deletes do.
        if let photos = try? modelContext.fetch(FetchDescriptor<FieldReportItemPhoto>()) {
            for fileName in photos.compactMap(\.localFileName) {
                PhotoStorageService.delete(fileName: fileName)
            }
        }
        if let floorPlans = try? modelContext.fetch(FetchDescriptor<ProjectFloorPlan>()) {
            for fileName in floorPlans.compactMap(\.localSourceFileName)
                + floorPlans.compactMap(\.localRenderedImageFileName) {
                FloorPlanStorageService.delete(fileName: fileName)
            }
        }
        do {
            try modelContext.delete(model: FieldReportItemPhoto.self)
            try modelContext.delete(model: FieldReportItemReference.self)
            try modelContext.delete(model: FieldReportItem.self)
            try modelContext.delete(model: FieldReport.self)
            try modelContext.delete(model: ProjectFloorPlan.self)
            try modelContext.delete(model: Project.self)
            try modelContext.save()
        } catch {
            print("SyncService: failed to clear local data after account change: \(error)")
        }
        triggerSync()
    }

    private func runSync() async {
        guard let modelContext else { return }
        do {
            try await pushPendingProjects(modelContext: modelContext)
            try await pushPendingFloorPlans(modelContext: modelContext)
            try await pushPendingReports(modelContext: modelContext)
            try await pushPendingItems(modelContext: modelContext)
            try await pushPendingItemReferences(modelContext: modelContext)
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
                    reportNumberPrefix: project.reportNumberPrefix,
                    createdBy: project.createdByUserID
                )
                try await SupabaseManager.client
                    .from("projects")
                    .upsert(dto, onConflict: "id")
                    .execute()
                project.existsRemotely = true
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
            guard let project = floorPlan.project, project.existsRemotely else { continue }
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

    /// Reports are the one place a *server-allocated* value comes back down, so
    /// unlike every other push here this is deliberately not a blanket upsert.
    ///
    /// `assign_report_number()` is a BEFORE INSERT trigger: it fires on every
    /// INSERT whose `report_number` is null - including the INSERT half of an
    /// `upsert(onConflict: "id")` that ends up taking the DO UPDATE branch. So
    /// re-upserting a report that already exists remotely but whose number the
    /// device hasn't recorded yet takes a *fresh* number off
    /// `projects.next_report_number` every single pass, racing that counter far
    /// ahead of the real reports (this is why one project here ended up with a
    /// single report numbered 95). Once the counter is out of step with the
    /// rows, any correction to it - the owner setting "Starting Report Number"
    /// back in Project Settings, say - hands out a number that is already taken
    /// and `field_reports_project_report_number_key` rejects the insert for good.
    ///
    /// Hence: insert exactly once, update forever after. `reportNumber != nil`
    /// is the "the server has this row" signal (the same one `deleteReport`
    /// uses), and an UPDATE never re-enters the trigger.
    private func pushPendingReports(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<FieldReport>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let reports = try modelContext.fetch(descriptor)
        guard !reports.isEmpty else { return }
        for report in reports {
            // `existsRemotely`, not `syncStatus`: the report's foreign key only
            // needs the project *row* to exist. A project stuck in `.failed`
            // because its own update was rejected must not take every report in
            // it hostage - that is exactly what produced an endless run of
            // never-numbered "DRAFT" reports.
            guard let project = report.project, project.existsRemotely else { continue }
            report.syncStatus = .syncing
            do {
                let dto = FieldReportInsertDTO(
                    id: report.id,
                    projectId: project.id,
                    reportNumber: report.reportNumber,
                    reportDate: DateOnly.string(from: report.reportDate),
                    title: report.title,
                    reporterId: report.reporterUserID,
                    weatherSummary: report.weatherSummary,
                    startTime: report.startTime,
                    generalNotes: report.generalNotes,
                    copies: report.copies,
                    includeGeneralNotes: report.includeGeneralNotes,
                    includeLocationPhotos: report.includeLocationPhotos,
                    includeFloorReferences: report.includeFloorReferences,
                    displayNumberOverride: report.displayNumberOverride,
                    status: report.statusRaw
                )
                if report.reportNumber == nil {
                    // `report_number` is absent from the payload (Codable omits
                    // nil optionals), so the trigger allocates it inside the
                    // same transaction as the INSERT - the only moment a number
                    // is ever chosen, by the one writer that can do it safely.
                    let row: FieldReportRowDTO = try await SupabaseManager.client
                        .from("field_reports")
                        .insert(dto)
                        .select()
                        .single()
                        .execute()
                        .value
                    report.reportNumber = row.reportNumber
                } else {
                    try await SupabaseManager.client
                        .from("field_reports")
                        .update(dto)
                        .eq("id", value: report.id)
                        .execute()
                }
                report.syncStatus = .synced
            } catch {
                report.syncStatus = .failed
                // The INSERT may well have committed with only the read-back
                // lost (a dropped connection, a backgrounded app). Adopt the
                // number the server already assigned rather than inserting
                // again next pass, which would burn a second number and then
                // fail on the primary key forever.
                if report.reportNumber == nil,
                   let assigned = try? await remoteReportNumber(id: report.id) {
                    report.reportNumber = assigned
                }
                print("SyncService: failed to push report \(report.id): \(error)")
            }
        }
        try modelContext.save()
    }

    private struct ReportNumberDTO: Decodable {
        var reportNumber: Int?

        enum CodingKeys: String, CodingKey {
            case reportNumber = "report_number"
        }
    }

    private struct ItemNumberDTO: Decodable {
        var itemNumber: Int?

        enum CodingKeys: String, CodingKey {
            case itemNumber = "item_number"
        }
    }

    /// The number the server holds for a report, or nil if there's no such row.
    private func remoteReportNumber(id: UUID) async throws -> Int? {
        let rows: [ReportNumberDTO] = try await SupabaseManager.client
            .from("field_reports")
            .select("report_number")
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first?.reportNumber
    }

    private func remoteItemNumber(id: UUID) async throws -> Int? {
        let rows: [ItemNumberDTO] = try await SupabaseManager.client
            .from("field_report_items")
            .select("item_number")
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first?.itemNumber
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
            // A server-assigned `reportNumber` means the parent row exists, which
            // is all the foreign key needs. `syncStatus == .synced` is a stricter
            // and wrong test: a report whose last *edit* was rejected sits in
            // `.failed` indefinitely, and gating on it strands every line item
            // captured on that report - the same trap that stopped reports
            // themselves from ever reaching the server.
            guard let report = item.report, report.reportNumber != nil else { continue }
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
                // Insert once, update forever after - `assign_item_number()` is a
                // BEFORE INSERT trigger over `field_reports.next_item_number`,
                // exactly like `assign_report_number()` over the project
                // counter, so re-upserting an already-inserted item takes a
                // fresh item number on every edit. See pushPendingReports.
                if item.itemNumber == nil {
                    let row: FieldReportItemRowDTO = try await SupabaseManager.client
                        .from("field_report_items")
                        .insert(dto)
                        .select()
                        .single()
                        .execute()
                        .value
                    item.itemNumber = row.itemNumber
                } else {
                    try await SupabaseManager.client
                        .from("field_report_items")
                        .update(dto)
                        .eq("id", value: item.id)
                        .execute()
                }
                item.syncStatus = .synced
            } catch {
                item.syncStatus = .failed
                if item.itemNumber == nil,
                   let assigned = try? await remoteItemNumber(id: item.id) {
                    item.itemNumber = assigned
                }
                print("SyncService: failed to push item \(item.id): \(error)")
            }
        }
        try modelContext.save()
    }

    /// Item references have two server-side foreign keys, so both ends must
    /// already exist remotely: the *citing* report (report_id) and the *cited*
    /// item (item_id, i.e. the local `originItemID`). The origin item lives on an
    /// earlier report and is therefore normally long since synced, but it's
    /// guarded anyway - an unsatisfied FK would come back as a hard Postgrest
    /// error and park the row in `.failed` for no good reason. There's no
    /// server-assigned column to read back, so this is a plain upsert with no
    /// `.select()` (same as pushPendingPhotos).
    private func pushPendingItemReferences(modelContext: ModelContext) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<FieldReportItemReference>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let references = try modelContext.fetch(descriptor)
        guard !references.isEmpty else { return }
        for reference in references {
            guard let report = reference.report, report.reportNumber != nil else { continue }
            guard let originItem = reference.originItem(in: modelContext),
                  originItem.itemNumber != nil else { continue }
            reference.syncStatus = .syncing
            do {
                let dto = FieldReportItemReferenceDTO(
                    id: reference.id,
                    reportId: report.id,
                    itemId: reference.originItemID,
                    note: reference.note,
                    sortOrder: reference.sortOrder,
                    createdBy: reference.createdByUserID
                )
                try await SupabaseManager.client
                    .from("field_report_item_references")
                    .upsert(dto, onConflict: "id")
                    .execute()
                reference.syncStatus = .synced
            } catch {
                reference.syncStatus = .failed
                print("SyncService: failed to push item reference \(reference.id): \(error)")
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
            guard let item = photo.item, item.itemNumber != nil else { continue }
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

    private struct ProjectMembershipDTO: Decodable {
        var projectId: UUID

        enum CodingKeys: String, CodingKey {
            case projectId = "project_id"
        }
    }

    private struct ProfileNameDTO: Decodable {
        var id: UUID
        var email: String
        var fullName: String?

        enum CodingKeys: String, CodingKey {
            case id, email
            case fullName = "full_name"
        }
    }

    /// The projects this account is actually a member of.
    ///
    /// The pull has to filter on this itself: `projects` and `field_reports`
    /// are both readable server-side by any signed-in user (`USING (true)`),
    /// while every *write* to them is gated on `is_project_member()`. Pulling
    /// unfiltered therefore handed a brand-new account every project in the
    /// database as if it owned them - which is how signing a second account into
    /// this device produced a report created inside someone else's project,
    /// consuming a number from that project's counter and then being rejected
    /// by RLS on every subsequent edit.
    private func memberProjectIDs() async throws -> [UUID] {
        guard let userID = AuthService.shared.currentUserID else { return [] }
        let rows: [ProjectMembershipDTO] = try await SupabaseManager.client
            .from("project_members")
            .select("project_id")
            .eq("user_id", value: userID)
            .eq("status", value: "active")
            .execute()
            .value
        return Array(Set(rows.map(\.projectId)))
    }

    /// Display names for a set of accounts, falling back to the email when a
    /// profile has no full name. Best-effort: an empty result just means reports
    /// show a blank author, never a failed pull.
    private func profileNames(for userIDs: Set<UUID>) async throws -> [UUID: String] {
        guard !userIDs.isEmpty else { return [:] }
        let rows: [ProfileNameDTO] = try await SupabaseManager.client
            .from("profiles")
            .select("id, email, full_name")
            .in("id", values: Array(userIDs))
            .execute()
            .value
        return rows.reduce(into: [:]) { result, row in
            let name = row.fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result[row.id] = name.isEmpty ? row.email : name
        }
    }

    private func pullRemoteData(modelContext: ModelContext) async throws {
        let memberIDs = try await memberProjectIDs()
        // Nothing shared with this account yet. Locally-created projects are
        // untouched - they carry their own `existsRemotely` from their push.
        guard !memberIDs.isEmpty else { return }

        // Projects
        let remoteProjects: [ProjectDTO] = try await SupabaseManager.client
            .from("projects")
            .select()
            .in("id", values: memberIDs)
            .execute()
            .value
        var localProjectsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<Project>()).map { ($0.id, $0) }
        )
        for row in remoteProjects {
            if let existing = localProjectsByID[row.id] {
                // Backfills the flag for projects that were already on this
                // device before it existed.
                existing.existsRemotely = true
                continue
            }
            let project = Project(
                id: row.id,
                name: row.name,
                number: row.number,
                clientName: row.clientName,
                location: row.location,
                levels: row.levels,
                reportNumberPrefix: row.reportNumberPrefix,
                createdByUserID: row.createdBy
            )
            project.existsRemotely = true
            project.syncStatus = .synced
            modelContext.insert(project)
            localProjectsByID[row.id] = project
        }
        try modelContext.save()

        // Floor plans (depend only on project, so pulled right after projects)
        let remoteFloorPlans: [ProjectFloorPlanRowDTO] = try await SupabaseManager.client
            .from("project_floor_plans")
            .select()
            .in("project_id", values: memberIDs)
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
            .in("project_id", values: memberIDs)
            .execute()
            .value
        let existingReportsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<FieldReport>()).map { ($0.id, $0) }
        )
        let projectsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<Project>()).map { ($0.id, $0) }
        )
        // "Report By" is locked to whoever created the report, so a collaborator
        // has to be able to read a name they never typed. The server only stores
        // `reporter_id`, so resolve it through `profiles` (world-readable) rather
        // than leaving every report written by someone else blank.
        let reporterNames = try await profileNames(for: Set(remoteReports.map(\.reporterId)))
        for row in remoteReports {
            if let existing = existingReportsByID[row.id] {
                // Display-only backfill for reports pulled before names were
                // resolved. Deliberately does not touch `syncStatus`:
                // `reporterName` is a local cache of a server-side id, not a
                // field this device owns or pushes.
                if existing.reporterName.isEmpty, let name = reporterNames[row.reporterId] {
                    existing.reporterName = name
                }
                continue
            }
            guard let project = projectsByID[row.projectId] else { continue }
            let report = FieldReport(
                id: row.id,
                project: project,
                // A pulled report is numbered by definition, so it needs no
                // draft ordinal - and seeding it from `report_number` is what
                // made the next locally-created draft label itself "DRAFT-N"
                // with N sitting right after the project's real numbering.
                localSequenceNumber: 0,
                reportDate: DateOnly.date(from: row.reportDate),
                title: row.title,
                reporterUserID: row.reporterId,
                reporterName: reporterNames[row.reporterId] ?? "",
                weatherSummary: row.weatherSummary,
                startTime: row.startTime,
                generalNotes: row.generalNotes,
                copies: row.copies,
                includeGeneralNotes: row.includeGeneralNotes,
                includeLocationPhotos: row.includeLocationPhotos,
                includeFloorReferences: row.includeFloorReferences
            )
            report.reportNumber = row.reportNumber
            report.displayNumberOverride = row.displayNumberOverride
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
        let existingItemsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<FieldReportItem>()).map { ($0.id, $0) }
        )
        let reportsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<FieldReport>()).map { ($0.id, $0) }
        )
        for row in remoteItems {
            if let existing = existingItemsByID[row.id] {
                mergeRemoteOrdering(row, into: existing)
                continue
            }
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

        // Item references (cited items from earlier reports). Attached to the
        // *citing* report only; `originItemID` is stored as the bare UUID that
        // came down the wire and is deliberately NOT resolved here - the origin
        // item's report may belong to a project this device only just joined and
        // hasn't pulled yet. Rendering resolves it lazily and tolerates nil.
        // `reportsByID` is rebuilt because the Items pull above may have inserted
        // reports' children but the dictionary itself predates this save.
        let remoteItemReferences: [FieldReportItemReferenceDTO] = try await SupabaseManager.client
            .from("field_report_item_references")
            .select()
            .execute()
            .value
        let existingReferenceIDs = Set(try modelContext.fetch(FetchDescriptor<FieldReportItemReference>()).map(\.id))
        let reportsForReferencesByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<FieldReport>()).map { ($0.id, $0) }
        )
        for row in remoteItemReferences where !existingReferenceIDs.contains(row.id) {
            guard let report = reportsForReferencesByID[row.reportId] else { continue }
            let reference = FieldReportItemReference(
                id: row.id,
                report: report,
                originItemID: row.itemId,
                note: row.note,
                sortOrder: row.sortOrder,
                createdByUserID: row.createdBy
            )
            reference.syncStatus = .synced
            modelContext.insert(reference)
        }
        try modelContext.save()
    }

    /// The one field the items pull is allowed to write back onto a row this
    /// device already has: `sort_order` (plus `item_number`, which the server
    /// owns outright and this device never invents).
    ///
    /// Ordering became a *printed* value when item numbers went positional - the
    /// insert-only pull meant one phone's reorder never reached anybody else's
    /// copy of the report, so two people exported the same report with different
    /// numbering. This is deliberately not a general update-on-pull: there is no
    /// `updated_at` comparison or conflict resolution anywhere in this file, so
    /// merging any other column would silently clobber edits that haven't been
    /// pushed yet. For the same reason the photo pull is left alone entirely -
    /// photo deletes are local-only with no tombstones, so refreshing them would
    /// resurrect deleted photos.
    ///
    /// `.synced` is the only state that can be safely overwritten: it means this
    /// device holds nothing the server doesn't already have. `.pending`/`.failed`
    /// rows carry unsynced user edits (including a reorder made offline) and
    /// must win locally until they push. Adopting a value must never `touch()`
    /// the row either - that would mark it dirty and push it straight back on the
    /// same pass, forever. Same precedent as `reporterName` above.
    private func mergeRemoteOrdering(_ row: FieldReportItemRowDTO, into item: FieldReportItem) {
        guard item.syncStatus == .synced else { return }
        if item.sortOrder != row.sortOrder {
            item.sortOrder = row.sortOrder
        }
        // Never back to nil: a nil `item_number` is SyncService's "this row has
        // never been inserted" signal, and clearing it would re-INSERT an item
        // that already exists, collide on the primary key, park it in `.failed`
        // and stop every photo on it from ever uploading again.
        if let remoteNumber = row.itemNumber, item.itemNumber != remoteNumber {
            item.itemNumber = remoteNumber
        }
    }

    // MARK: - Remote delete

    /// Removing a cited item is the one user-facing delete in the app that has
    /// to reach the server. Photo deletes today are local-only
    /// (`LineItemCaptureView.deletePhoto`) - there is no deferred-delete/tombstone
    /// machinery anywhere - but a local-only delete here would be undone by the
    /// very next pull, which re-inserts any remote row the device is missing. So
    /// the delete is mirrored best-effort and immediately: on failure the
    /// reference simply reappears on a later pull, which is recoverable (remove
    /// it again) and can never lose captured data, since a reference owns none.
    func deleteItemReference(_ reference: FieldReportItemReference, modelContext: ModelContext) {
        let id = reference.id
        let existedRemotely = reference.syncStatus == .synced
        modelContext.delete(reference)
        try? modelContext.save()
        guard existedRemotely, isOnline, AuthService.shared.currentUserID != nil else { return }
        Task {
            do {
                try await SupabaseManager.client
                    .from("field_report_item_references")
                    .delete()
                    .eq("id", value: id)
                    .execute()
            } catch {
                print("SyncService: failed to delete remote item reference \(id): \(error)")
            }
        }
    }

    /// Deleting a whole report has to reach the server for exactly the same
    /// reason as `deleteItemReference` above: a local-only delete is undone by
    /// the very next pull.
    ///
    /// Locally, SwiftData's `.cascade` rules already take the report's items,
    /// photos and item references with it - but not the photo *files* on disk,
    /// so those are removed explicitly the way `LineItemCaptureView.deletePhoto`
    /// does, otherwise they'd sit in the photo directory forever with nothing
    /// left pointing at them.
    ///
    /// Remotely, one DELETE on `field_reports` is enough for the rows:
    /// `field_report_items`, `field_report_item_photos` and
    /// `field_report_item_references` all cascade from it in Postgres.
    /// `field_report_items.carried_from_item_id` is the one foreign key pointing
    /// *into* this report that does **not** cascade (a later report's follow-up
    /// item cites the original item it resolved), so those citations are
    /// unlinked first - without that, Postgres rejects the whole delete. The
    /// uploaded photo objects are then swept out of Storage, since nothing can
    /// reach them once their rows are gone.
    ///
    /// Best-effort throughout, like every other network call here: if the remote
    /// half fails, the report reappears on a later pull and can be deleted
    /// again - it can't lose anything the server didn't already have.
    func deleteReport(_ report: FieldReport, modelContext: ModelContext) {
        let id = report.id
        let photos = report.items.flatMap(\.photos)
        let itemIDs = report.items.map(\.id)
        let storagePaths = photos.compactMap(\.storagePath)
        let localFileNames = photos.compactMap(\.localFileName)
        // A server-assigned `reportNumber` is the reliable "this row exists
        // remotely" signal: `syncStatus` is back to `.pending` on any report
        // that's been edited since it last synced.
        let existedRemotely = report.syncStatus == .synced || report.reportNumber != nil

        modelContext.delete(report)
        try? modelContext.save()
        for fileName in localFileNames {
            PhotoStorageService.delete(fileName: fileName)
        }

        guard existedRemotely, isOnline, AuthService.shared.currentUserID != nil else { return }
        Task {
            do {
                if !itemIDs.isEmpty {
                    try await SupabaseManager.client
                        .from("field_report_items")
                        .update(["carried_from_item_id": AnyJSON.null])
                        .in("carried_from_item_id", values: itemIDs)
                        .execute()
                }
                try await SupabaseManager.client
                    .from("field_reports")
                    .delete()
                    .eq("id", value: id)
                    .execute()
                if !storagePaths.isEmpty {
                    _ = try await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .remove(paths: storagePaths)
                }
            } catch {
                print("SyncService: failed to delete remote report \(id): \(error)")
            }
        }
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
