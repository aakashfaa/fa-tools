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
    /// The account whose local data has been checked by
    /// `prepareLocalData(for:modelContext:)`. No pass may start for any other
    /// account: a pass that ran between a sign-in and the account-change wipe
    /// would push the previous user's pending rows under the new user's
    /// session, pull the new user's rows only for the wipe to delete them, and
    /// still be holding models the wipe has just deleted.
    private var preparedAccountID: UUID?

    private static let lastSignedInUserKey = "SyncService.lastSignedInUserID"
    private static let photoSizeColumnKey = "SyncService.serverHasPhotoSizeColumn"

    /// `field_reports.photo_size` arrived in a later migration than this
    /// build's first upload. Sending a column PostgREST doesn't know rejects
    /// the whole upsert, which would strand every report in `.failed` if the
    /// app ever shipped ahead of the migration. So the column is only sent once
    /// a pulled row has actually carried it; until then the size is a
    /// device-local preference and everything else keeps syncing.
    private static var serverHasPhotoSizeColumn: Bool {
        get { UserDefaults.standard.bool(forKey: photoSizeColumnKey) }
        set { UserDefaults.standard.set(newValue, forKey: photoSizeColumnKey) }
    }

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
        guard isOnline, let userID = AuthService.shared.currentUserID, modelContext != nil else { return }
        guard preparedAccountID == userID else { return }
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
                && self.preparedAccountID != nil
                && self.preparedAccountID == AuthService.shared.currentUserID
            self.syncTask = nil
        }
    }

    /// Pull-to-refresh: run a pass and return once it has finished, so the
    /// refresh spinner reflects real work. Never starts a pass of its own next
    /// to one already running (same coalescing rule as `triggerSync`): a pass
    /// in flight may have already done its pull, so another one is queued and
    /// this waits for the whole chain, which ends with that fresh pass.
    func syncNow() async {
        if syncTask != nil {
            needsAnotherPass = true
        } else {
            triggerSync()
        }
        // Offline / signed out / not yet prepared: triggerSync was a no-op and
        // there is nothing to wait for.
        guard let task = syncTask else { return }
        await task.value
    }

    /// SwiftData outlives a log-out, so signing a *different* account into the
    /// same device used to leave the previous user's projects and reports on
    /// screen, looking editable. They are not: the server scopes reads and
    /// writes to project members, so every push of an inherited row is
    /// rejected forever - and worse, a brand-new account could open one of
    /// those inherited projects, create a report in it, and take a number out
    /// of a project it has no access to. Clearing once, at the moment the
    /// account changes, is the only point where that can be caught before the
    /// user acts.
    ///
    /// Called by RootView's signed-in gate *before* ProjectsListView exists, so
    /// the previous account's list never flashes on screen, and sync passes are
    /// held off (`preparedAccountID`) until this has run for the account.
    ///
    /// A first run (nothing recorded yet) only records the current account - it
    /// must never wipe the data of the user who was already signed in when this
    /// shipped.
    func prepareLocalData(for userID: UUID, modelContext: ModelContext) async {
        if preparedAccountID == userID { return }

        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.lastSignedInUserKey)
        // The "My Photos" archive is per-user on disk; a different account on
        // this device must never be able to browse the previous one's shots.
        // Runs before the first-run guard below so archives left by any other
        // account are cleared even on the very first sign-in after this ships.
        PhotoArchiveService.deleteArchives(otherThan: userID)

        if let previous, previous != userID.uuidString {
            // A pass started under the previous session may still be running
            // (it is never cancelled - see triggerSync). Let it finish before
            // deleting the models it is iterating over.
            if let running = syncTask { await running.value }
            // Signed out / switched again while waiting: the gate for the
            // newer account runs this from the top; don't record a stale one.
            guard AuthService.shared.currentUserID == userID else { return }
            guard wipeLocalData(modelContext: modelContext) else {
                // Neither recorded nor prepared: the next launch retries the
                // wipe, and no pass runs meanwhile - a pass would push the
                // previous account's leftovers under this account's token.
                return
            }
        }
        // Recorded only after the wipe: if the app dies mid-wipe, the next
        // launch still sees the account change and finishes the job.
        defaults.set(userID.uuidString, forKey: Self.lastSignedInUserKey)
        preparedAccountID = userID
        triggerSync()
    }

    /// Deletes every local row and the files they point at.
    ///
    /// Object-by-object on purpose. The previous version used SwiftData's batch
    /// `modelContext.delete(model:)`, which throws on these models (batch
    /// deletes run below the object graph, so they trip the to-one inverses /
    /// cascade rules) - and as it only `print`ed the error, the switch-account
    /// wipe silently did nothing and the previous account's projects stayed on
    /// screen. A batch delete also bypasses objects the context already has in
    /// memory, so even when it works a later save can write them straight back.
    /// Fetching and deleting each object goes through the context itself, so
    /// nothing survives in memory either.
    ///
    /// Children first, then parents: every relationship is `.cascade`, so a
    /// parent would take its children anyway, but orphans (a photo whose item
    /// is already gone, say) are only reachable by fetching their own type.
    @discardableResult
    private func wipeLocalData(modelContext: ModelContext) -> Bool {
        // Rows cascade, but the files they point at don't - same cleanup the
        // per-photo and per-report deletes do. Values are read before any
        // delete; a deleted model must not be touched again.
        let photos = (try? modelContext.fetch(FetchDescriptor<FieldReportItemPhoto>())) ?? []
        let photoFileNames = photos.compactMap(\.localFileName)
        let floorPlans = (try? modelContext.fetch(FetchDescriptor<ProjectFloorPlan>())) ?? []
        let floorPlanFileNames = floorPlans.compactMap(\.localSourceFileName)
            + floorPlans.compactMap(\.localRenderedImageFileName)

        for photo in photos { modelContext.delete(photo) }
        for reference in (try? modelContext.fetch(FetchDescriptor<FieldReportItemReference>())) ?? [] {
            modelContext.delete(reference)
        }
        for item in (try? modelContext.fetch(FetchDescriptor<FieldReportItem>())) ?? [] {
            modelContext.delete(item)
        }
        for report in (try? modelContext.fetch(FetchDescriptor<FieldReport>())) ?? [] {
            modelContext.delete(report)
        }
        for floorPlan in floorPlans { modelContext.delete(floorPlan) }
        for project in (try? modelContext.fetch(FetchDescriptor<Project>())) ?? [] {
            modelContext.delete(project)
        }
        do {
            try modelContext.save()
        } catch {
            print("SyncService: failed to clear local data after account change: \(error)")
            modelContext.rollback()
            return false
        }

        for fileName in photoFileNames { PhotoStorageService.delete(fileName: fileName) }
        for fileName in floorPlanFileNames { FloorPlanStorageService.delete(fileName: fileName) }
        PhotoImageLoader.removeAll()

        // Loud, not silent, if anything is still there - that is exactly the
        // failure that went unnoticed before.
        let leftover = ((try? modelContext.fetchCount(FetchDescriptor<Project>())) ?? 0)
            + ((try? modelContext.fetchCount(FetchDescriptor<FieldReport>())) ?? 0)
        if leftover > 0 {
            print("SyncService: \(leftover) project/report rows survived the account-change wipe")
            return false
        }
        return true
    }

    private func runSync() async {
        guard let modelContext, let accountID = preparedAccountID else { return }
        do {
            // Re-checked between stages: a pass is never cancelled, so one
            // started under account A can still be running after A signs out
            // and B signs in. Every request it made from then on would carry
            // B's token - and `projects` INSERT stamps `created_by` from the
            // token (set_project_created_by), so pushing A's never-synced
            // project would create it on the server *owned by B*. Stopping at
            // the next stage boundary also keeps prepareLocalData's wait short.
            try ensureAccount(accountID)
            try await pushPendingProjects(modelContext: modelContext)
            try ensureAccount(accountID)
            try await pushPendingFloorPlans(modelContext: modelContext)
            try ensureAccount(accountID)
            try await pushPendingReports(modelContext: modelContext)
            try ensureAccount(accountID)
            try await pushPendingItems(modelContext: modelContext)
            try ensureAccount(accountID)
            try await pushPendingItemReferences(modelContext: modelContext)
            try ensureAccount(accountID)
            try await pushPendingPhotos(modelContext: modelContext, accountID: accountID)
            try ensureAccount(accountID)
            try await pullRemoteData(modelContext: modelContext, accountID: accountID)
            purgeEligibleLocalPhotos(modelContext: modelContext)
        } catch {
            print("SyncService: sync pass failed: \(error)")
        }
    }

    /// Throws unless `accountID` is still both the signed-in account and the
    /// one whose local data is on the device.
    private func ensureAccount(_ accountID: UUID) throws {
        guard preparedAccountID == accountID,
              AuthService.shared.currentUserID == accountID else { throw SyncError.signedOut }
    }

    /// Like `ensureAccount`, and also makes sure the next request will really
    /// carry this account's token. supabase-swift falls back to the bare anon
    /// key when it can't produce a session (refresh failed), and with
    /// member-only RLS an anon read doesn't fail - it returns *zero rows*. To
    /// `removeRevokedProjects` and the deletion passes that would read as
    /// "everything was revoked/deleted" and strip the device. Called right
    /// before every read whose emptiness drives a delete.
    private func ensureAuthenticatedRead(as accountID: UUID) async throws {
        try ensureAccount(accountID)
        let session = try await SupabaseManager.client.auth.session
        guard session.user.id == accountID else { throw SyncError.signedOut }
        try ensureAccount(accountID)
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
            // May have been deleted (ReportDetailView) while an earlier
            // report's request was awaited; a deleted model must not be read.
            if Self.isGone(report) { continue }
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
                    // Omitted (nil is never encoded) until a pull has proven
                    // the server has the column - see `serverHasPhotoSizeColumn`.
                    photoSize: Self.serverHasPhotoSizeColumn ? report.photoSizeRaw : nil,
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
                    // Deleted on this device while the insert was in flight:
                    // deleteReport skipped the remote DELETE (no number yet),
                    // so remove the row just created - same as pushPendingItems.
                    if Self.isGone(report) {
                        _ = try? await SupabaseManager.client
                            .from("field_reports")
                            .delete()
                            .eq("id", value: dto.id)
                            .execute()
                        continue
                    }
                    report.reportNumber = row.reportNumber
                } else {
                    try await SupabaseManager.client
                        .from("field_reports")
                        .update(dto)
                        .eq("id", value: dto.id)
                        .execute()
                }
                if Self.isGone(report) { continue }
                report.syncStatus = .synced
            } catch {
                if Self.isGone(report) { continue }
                report.syncStatus = .failed
                // The INSERT may well have committed with only the read-back
                // lost (a dropped connection, a backgrounded app). Adopt the
                // number the server already assigned rather than inserting
                // again next pass, which would burn a second number and then
                // fail on the primary key forever.
                let reportID = report.id
                if report.reportNumber == nil,
                   let assigned = try? await remoteReportNumber(id: reportID),
                   !Self.isGone(report) {
                    report.reportNumber = assigned
                }
                print("SyncService: failed to push report \(reportID): \(error)")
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
            // May have been deleted while an earlier item's request was awaited.
            if Self.isGone(item) { continue }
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
                    // Deleted on this device while the insert was in flight
                    // (SyncService.deleteItem): its DELETE may have reached the
                    // server first and matched nothing, so remove the row just
                    // created - otherwise the next pull resurrects the item.
                    // The dead model itself must not be written to.
                    if item.isDeleted || item.modelContext == nil {
                        _ = try? await SupabaseManager.client
                            .from("field_report_items")
                            .delete()
                            .eq("id", value: dto.id)
                            .execute()
                        continue
                    }
                    item.itemNumber = row.itemNumber
                } else {
                    try await SupabaseManager.client
                        .from("field_report_items")
                        .update(dto)
                        .eq("id", value: dto.id)
                        .execute()
                }
                // Deleted on this device mid-request (an UPDATE racing the
                // delete matches nothing afterwards - nothing to undo).
                if Self.isGone(item) { continue }
                item.syncStatus = .synced
            } catch {
                if Self.isGone(item) { continue }
                item.syncStatus = .failed
                let itemID = item.id
                if item.itemNumber == nil,
                   let assigned = try? await remoteItemNumber(id: itemID),
                   !Self.isGone(item) {
                    item.itemNumber = assigned
                }
                print("SyncService: failed to push item \(itemID): \(error)")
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

    private func pushPendingPhotos(modelContext: ModelContext, accountID: UUID) async throws {
        let pendingRaw = SyncStatus.pending.rawValue
        let failedRaw = SyncStatus.failed.rawValue
        let descriptor = FetchDescriptor<FieldReportItemPhoto>(
            predicate: #Predicate { $0.syncStatusRaw == pendingRaw || $0.syncStatusRaw == failedRaw }
        )
        let photos = try modelContext.fetch(descriptor)
        guard !photos.isEmpty else { return }
        for photo in photos {
            // The long stage (one upload per photo): stop as soon as the
            // account changes rather than after the whole queue - see runSync.
            // The photos not reached stay `.pending`/`.failed` for next pass.
            guard preparedAccountID == accountID,
                  AuthService.shared.currentUserID == accountID else { break }
            // May have been deleted while an earlier photo's upload was awaited.
            if Self.isGone(photo) { continue }
            guard let item = photo.item, item.itemNumber != nil else { continue }
            // Captured before any await: if the photo (or its item) is deleted
            // on this device mid-upload, neither model may be read again.
            let photoID = photo.id
            let itemID = item.id
            photo.syncStatus = .syncing
            do {
                var storagePath = photo.storagePath
                if storagePath == nil, let localFileName = photo.localFileName {
                    let data = try PhotoStorageService.data(for: localFileName)
                    let path = Self.photoStoragePath(photoID: photoID, itemID: itemID,
                                                     projectID: item.report?.project?.id)
                    try await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .upload(path: path, file: data, options: FileOptions(contentType: "image/jpeg"))
                    // Deleted while uploading (SyncService.deletePhoto): its
                    // cleanup ran before this object existed, so remove it
                    // here, and don't write to the dead model.
                    if Self.isGone(photo) {
                        _ = try? await SupabaseManager.client.storage
                            .from(SupabaseConfig.assetsBucket)
                            .remove(paths: [path])
                        continue
                    }
                    storagePath = path
                    photo.storagePath = path
                    photo.uploadedAt = .now
                }
                guard let finalPath = storagePath else {
                    photo.syncStatus = .failed
                    continue
                }
                let dto = FieldReportItemPhotoInsertDTO(
                    id: photoID,
                    itemId: itemID,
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
                // Same race as pushPendingItems: the photo's remote DELETE may
                // have reached the server before this upsert and matched
                // nothing, so the row (and its object) would otherwise be
                // resurrected by the next pull on every device.
                if Self.isGone(photo) {
                    _ = try? await SupabaseManager.client
                        .from("field_report_item_photos")
                        .delete()
                        .eq("id", value: photoID)
                        .execute()
                    _ = try? await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .remove(paths: [finalPath])
                    continue
                }
                photo.syncStatus = .synced
            } catch {
                if Self.isGone(photo) { continue }
                photo.syncStatus = .failed
                print("SyncService: failed to push photo \(photoID): \(error)")
            }
        }
        try modelContext.save()
    }

    /// True once a model has been deleted from its context (saved or not).
    /// Such a model must not be read or written.
    private static func isGone(_ model: some PersistentModel) -> Bool {
        model.isDeleted || model.modelContext == nil
    }

    /// `<projectId>/<itemId>/<photoId>.jpg` - deterministic, so a delete can
    /// find the object even when the device never recorded the path (upload
    /// committed, local bookkeeping lost).
    private static func photoStoragePath(photoID: UUID, itemID: UUID, projectID: UUID?) -> String {
        "\(projectID?.uuidString ?? "unassigned")/\(itemID.uuidString)/\(photoID.uuidString).jpg"
    }

    // MARK: - Pull

    private enum SyncError: Error {
        case signedOut
    }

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
    ///
    /// Throws rather than returning `[]` when signed out mid-pass: an empty
    /// list means "member of nothing" to `removeRevokedProjects`, and must
    /// only ever come from the server.
    private func memberProjectIDs(accountID: UUID) async throws -> [UUID] {
        // Also rules out the anon-key fallback - see ensureAuthenticatedRead.
        try await ensureAuthenticatedRead(as: accountID)
        let userID = accountID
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

    /// Every row of `table` visible to this account, fetched in pages.
    ///
    /// PostgREST silently truncates a response at its max-rows setting (1000
    /// by default), and a truncated pull is worse than a slow one: rows past
    /// the cap never arrive, and the deletion passes below would read their
    /// absence as "deleted on another device". Keyset pagination (`id >
    /// last`) rather than offsets, so a row inserted or deleted between two
    /// page requests can't shift the window and skip a neighbour. It stops only
    /// on an *empty* page - a short page might just mean the server's cap is
    /// lower than `pageSize` - so a returned array is always complete.
    private func fetchAllRows<Row: Decodable & Identifiable>(
        from table: String,
        accountID: UUID,
        pageSize: Int = 1000
    ) async throws -> [Row] where Row.ID == UUID {
        var rows: [Row] = []
        var lastID: UUID?
        while true {
            // Per page: an anon-key page comes back empty, which would end the
            // loop with a silently truncated result (see ensureAuthenticatedRead).
            try await ensureAuthenticatedRead(as: accountID)
            var query = SupabaseManager.client.from(table).select()
            if let lastID {
                query = query.gt("id", value: lastID)
            }
            let page: [Row] = try await query
                .order("id", ascending: true)
                .limit(pageSize)
                .execute()
                .value
            guard let last = page.last else { break }
            rows.append(contentsOf: page)
            lastID = last.id
        }
        return rows
    }

    private func pullRemoteData(modelContext: ModelContext, accountID: UUID) async throws {
        // A thrown error here aborts the whole pull - deliberately. A failed
        // membership lookup must never be mistaken for "member of nothing",
        // which would make every project on the device look revoked below.
        let memberIDs = try await memberProjectIDs(accountID: accountID)

        // Access removed on the server (removed from a project, or the project
        // deleted) has to show here too: with read RLS now scoped to members,
        // such a project can neither pull nor push again, so it only lingers
        // as a dead, editable-looking copy. Runs before the empty-membership
        // return below, because an account removed from its *last* project is
        // precisely the one that must lose it.
        try removeRevokedProjects(memberIDs: Set(memberIDs), modelContext: modelContext)

        // Nothing shared with this account. Locally-created projects that have
        // never reached the server are untouched (`existsRemotely == false`).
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
        if remoteReports.contains(where: { $0.photoSize != nil }) {
            Self.serverHasPhotoSizeColumn = true
        }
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
            if let photoSize = row.photoSize { report.photoSizeRaw = photoSize }
            report.displayNumberOverride = row.displayNumberOverride
            report.statusRaw = row.status
            report.syncStatus = .synced
            modelContext.insert(report)
        }
        try modelContext.save()

        // Items (paged - see fetchAllRows; RLS scopes them to member projects)
        let remoteItems: [FieldReportItemRowDTO] = try await fetchAllRows(from: "field_report_items", accountID: accountID)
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

        // Deletion pass: an item removed on another device must disappear here
        // too (there are no tombstones, so absence from the server is the only
        // signal). Deliberately conservative:
        // - the fetched set is complete: `fetchAllRows` pages until the server
        //   runs dry (this used to be a `count < 1000` guard against PostgREST's
        //   max-rows truncation, which also switched the pass off for good
        //   once a team passed 1000 items);
        // - only `.synced` items with a server `itemNumber` (never unsynced
        //   `.pending`/`.failed` local work);
        // - only items whose report was part of this pull, so we know we can
        //   actually see that report's items.
        do {
            let remoteItemIDs = Set(remoteItems.map(\.id))
            let pulledReportIDs = Set(remoteReports.map(\.id))
            let localItems = try modelContext.fetch(FetchDescriptor<FieldReportItem>())
            var removed = false
            for item in localItems {
                guard item.syncStatus == .synced,
                      item.itemNumber != nil,
                      let reportID = item.report?.id,
                      pulledReportIDs.contains(reportID),
                      !remoteItemIDs.contains(item.id) else { continue }
                // The item itself can be `.synced` while a photo captured on it
                // is still queued (its push failed on the now-missing FK).
                // Cascading the item would silently take that photo and its
                // only copy on disk - same rule as removeRevokedProjects: keep
                // anything holding unsynced work.
                if item.photos.contains(where: { $0.syncStatus != .synced }) { continue }
                let id = item.id
                let photoIDs = item.photos.map(\.id)
                let fileNames = item.photos.compactMap(\.localFileName)
                modelContext.delete(item)
                removeLocalTraces(ofDeletedItemID: id, modelContext: modelContext)
                for fileName in fileNames { PhotoStorageService.delete(fileName: fileName) }
                for photoID in photoIDs { PhotoImageLoader.evict(photoID: photoID) }
                removed = true
            }
            if removed { try modelContext.save() }
        }

        try await pullPhotos(pulledReportIDs: Set(remoteReports.map(\.id)), accountID: accountID,
                             modelContext: modelContext)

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

    /// Photos: insert-only, like every other table here, plus a deletion pass.
    ///
    /// Photos were long never pulled at all, because photo deletes were
    /// local-only and pulling would have resurrected every deleted photo. Now
    /// that `deletePhoto` mirrors the delete to the server (and pushPendingPhotos
    /// cleans up after a delete that raced an upload), the server is
    /// authoritative for which photos exist, and a collaborator - or this same
    /// user after a reinstall or account switch - no longer sees items with no
    /// photos. A pulled photo has no local file (`localFileName == nil`); it is
    /// displayed through PhotoImageLoader and exported via `storagePath`.
    ///
    /// No per-project filter in the query: RLS already limits the rows to
    /// member projects, and an `item_id IN (...)` list of every local item
    /// would outgrow a URL long before it helped. Rows for items this device
    /// doesn't have are simply skipped.
    private func pullPhotos(pulledReportIDs: Set<UUID>, accountID: UUID,
                            modelContext: ModelContext) async throws {
        let remotePhotos: [FieldReportItemPhotoRowDTO] = try await fetchAllRows(
            from: "field_report_item_photos", accountID: accountID)
        let existingPhotoIDs = Set(try modelContext.fetch(FetchDescriptor<FieldReportItemPhoto>()).map(\.id))
        let itemsByID = Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<FieldReportItem>()).map { ($0.id, $0) }
        )
        for row in remotePhotos where !existingPhotoIDs.contains(row.id) {
            guard let item = itemsByID[row.itemId] else { continue }
            let photo = FieldReportItemPhoto(
                id: row.id,
                item: item,
                slot: PhotoSlot(rawValue: row.slot) ?? .description,
                sortOrder: row.sortOrder,
                localFileName: nil,
                gpsLat: row.gpsLat,
                gpsLng: row.gpsLng,
                createdByUserID: row.createdBy
            )
            photo.storagePath = row.storagePath
            // It is uploaded - that's where it came from. Also what makes the
            // export path and `isEligibleForLocalCleanup` treat it correctly.
            photo.uploadedAt = row.createdAt ?? .now
            if let createdAt = row.createdAt { photo.createdAt = createdAt }
            photo.floorLevel = row.floorLevel
            photo.floorX = row.floorX
            photo.floorY = row.floorY
            photo.syncStatus = .synced
            modelContext.insert(photo)
        }
        try modelContext.save()

        // Deletion pass, same rules as the items pass above: the fetched set
        // is complete (fetchAllRows), and only photos this device holds nothing
        // unique for are removed - `.synced` with a `storagePath` (so the
        // server had the row at some point) on an item whose report was in
        // this pull. `.pending`/`.failed`/`.syncing` photos are local work,
        // and a photo mid-upload is `.syncing`, never `.synced`.
        let remotePhotoIDs = Set(remotePhotos.map(\.id))
        var removed = false
        for photo in try modelContext.fetch(FetchDescriptor<FieldReportItemPhoto>()) {
            guard photo.syncStatus == .synced,
                  photo.storagePath != nil,
                  let reportID = photo.item?.report?.id,
                  pulledReportIDs.contains(reportID),
                  !remotePhotoIDs.contains(photo.id) else { continue }
            let id = photo.id
            let fileName = photo.localFileName
            modelContext.delete(photo)
            if let fileName { PhotoStorageService.delete(fileName: fileName) }
            PhotoImageLoader.evict(photoID: id)
            removed = true
        }
        if removed { try modelContext.save() }
    }

    /// Deletes local projects this account can no longer see on the server.
    ///
    /// Only projects that are known to have existed remotely
    /// (`existsRemotely`) and are not in the membership list - a project
    /// created offline and never pushed is never touched. And never at the cost
    /// of unsynced work: if anything in the project is still `.pending`,
    /// `.failed` or `.syncing`, the whole project stays, so nothing captured on
    /// this device is lost (it will simply keep failing to push until access is
    /// restored, which is visible and recoverable; a silent delete is not).
    ///
    /// Removing a project from a device has no server side: this is purely a
    /// local consequence of the server's decision.
    private func removeRevokedProjects(memberIDs: Set<UUID>, modelContext: ModelContext) throws {
        let unsynced: Set<SyncStatus> = [.pending, .failed, .syncing]
        var removed = false
        for project in try modelContext.fetch(FetchDescriptor<Project>()) {
            guard project.existsRemotely, !memberIDs.contains(project.id) else { continue }
            let reports = project.reports
            let items = reports.flatMap(\.items)
            let photos = items.flatMap(\.photos)
            let hasLocalWork = unsynced.contains(project.syncStatus)
                || project.floorPlans.contains { unsynced.contains($0.syncStatus) }
                || reports.contains { unsynced.contains($0.syncStatus) }
                || reports.flatMap(\.itemReferences).contains { unsynced.contains($0.syncStatus) }
                || items.contains { unsynced.contains($0.syncStatus) }
                || photos.contains { unsynced.contains($0.syncStatus) }
            if hasLocalWork { continue }

            // Values first; the models are gone after `delete`.
            let photoIDs = photos.map(\.id)
            let photoFileNames = photos.compactMap(\.localFileName)
            let floorPlanFileNames = project.floorPlans.compactMap(\.localSourceFileName)
                + project.floorPlans.compactMap(\.localRenderedImageFileName)
            // Cascade takes reports, items, photos, references and floor plans.
            modelContext.delete(project)
            for fileName in photoFileNames { PhotoStorageService.delete(fileName: fileName) }
            for fileName in floorPlanFileNames { FloorPlanStorageService.delete(fileName: fileName) }
            for photoID in photoIDs { PhotoImageLoader.evict(photoID: photoID) }
            removed = true
        }
        if removed { try modelContext.save() }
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
    /// pushed yet. The photo pull is insert-only for the same reason (and only
    /// became possible at all once photo deletes reached the server - see
    /// `pullPhotos`).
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

    /// Removing a cited item has to reach the server: there is no
    /// deferred-delete/tombstone machinery anywhere, so a local-only delete
    /// here would be undone by the very next pull, which re-inserts any remote
    /// row the device is missing. So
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

    /// Deleting a line item has to reach the server for the same reason as
    /// `deleteReport`/`deleteItemReference`: there are no tombstones, so a
    /// local-only delete would be undone by the very next pull, which
    /// re-inserts any remote item the device is missing.
    ///
    /// Locally, SwiftData's cascade removes the item's photo rows but not the
    /// files on disk, so those are deleted explicitly. Citations of this item
    /// from other reports (`FieldReportItemReference.originItemID` is a bare
    /// UUID, not a relationship) are removed by hand, and local follow-up items
    /// that carried it forward lose their `carriedFromItemID` - mirroring what
    /// Postgres does (`ON DELETE SET NULL`).
    ///
    /// Remotely, one DELETE on `field_report_items` cascades
    /// `field_report_item_photos` and `field_report_item_references`; the
    /// uploaded photo objects are then swept out of Storage since nothing can
    /// reach them afterwards. Best-effort like the siblings: on failure the item
    /// reappears on a later pull and can be deleted again.
    ///
    /// The owning report is marked touched, matching how every other child
    /// change (e.g. removing a reference) is treated in `ReportDetailView`.
    func deleteItem(_ item: FieldReportItem, modelContext: ModelContext) {
        let id = item.id
        let photos = item.photos
        let storagePaths = photos.compactMap(\.storagePath)
        let localFileNames = photos.compactMap(\.localFileName)
        let owningReport = item.report

        modelContext.delete(item)
        removeLocalTraces(ofDeletedItemID: id, modelContext: modelContext)
        if let owningReport {
            owningReport.updatedAt = .now
            if owningReport.syncStatus == .synced { owningReport.syncStatus = .pending }
        }
        try? modelContext.save()
        for fileName in localFileNames {
            PhotoStorageService.delete(fileName: fileName)
        }

        // No "exists remotely" gate: an item whose first insert is in flight
        // (`.syncing`) or whose read-back was lost (`.failed`, no number yet)
        // can exist on the server with nothing local saying so, and a DELETE
        // that matches no row is harmless. See also pushPendingItems.
        guard isOnline, AuthService.shared.currentUserID != nil else { return }
        Task {
            do {
                try await SupabaseManager.client
                    .from("field_report_items")
                    .delete()
                    .eq("id", value: id)
                    .execute()
                if !storagePaths.isEmpty {
                    _ = try await SupabaseManager.client.storage
                        .from(SupabaseConfig.assetsBucket)
                        .remove(paths: storagePaths)
                }
            } catch {
                print("SyncService: failed to delete remote item \(id): \(error)")
            }
        }
    }

    /// Deleting a photo has to reach the server now that photos are pulled
    /// (`pullPhotos`): a local-only delete would be resurrected by the next
    /// pull, on this device and on every collaborator's.
    ///
    /// Locally: the row, its capture file and any cached download. Remotely:
    /// the `field_report_item_photos` row, then the Storage object. Best-effort
    /// like `deleteItem` - on failure (or offline) the photo reappears on a
    /// later pull and can be deleted again; it can't lose anything the server
    /// didn't already have.
    ///
    /// Callers own marking the item touched / triggering sync, as they did
    /// before this existed.
    func deletePhoto(_ photo: FieldReportItemPhoto, modelContext: ModelContext) {
        let id = photo.id
        let localFileName = photo.localFileName
        // The recorded path, or the deterministic one when an upload is in
        // flight / its bookkeeping was lost. Removing a missing object is a
        // harmless no-op.
        var storagePaths: [String] = []
        if let path = photo.storagePath { storagePaths.append(path) }
        if let item = photo.item {
            let derived = Self.photoStoragePath(photoID: id, itemID: item.id,
                                                projectID: item.report?.project?.id)
            if !storagePaths.contains(derived) { storagePaths.append(derived) }
        }

        modelContext.delete(photo)
        try? modelContext.save()
        if let localFileName { PhotoStorageService.delete(fileName: localFileName) }
        PhotoImageLoader.evict(photoID: id)

        // No "exists remotely" gate, for the same reason as deleteItem: a photo
        // whose upsert is in flight (`.syncing`) may exist on the server with
        // nothing local saying so. The rest of that race is closed in
        // pushPendingPhotos, which re-checks for deletion after each await.
        guard isOnline, AuthService.shared.currentUserID != nil else { return }
        Task {
            do {
                try await SupabaseManager.client
                    .from("field_report_item_photos")
                    .delete()
                    .eq("id", value: id)
                    .execute()
                _ = try await SupabaseManager.client.storage
                    .from(SupabaseConfig.assetsBucket)
                    .remove(paths: storagePaths)
            } catch {
                print("SyncService: failed to delete remote photo \(id): \(error)")
            }
        }
    }

    /// Local mirror of the server-side cascade / SET NULL for a removed item.
    /// Does not save.
    private func removeLocalTraces(ofDeletedItemID id: UUID, modelContext: ModelContext) {
        if let refs = try? modelContext.fetch(
            FetchDescriptor<FieldReportItemReference>(predicate: #Predicate { $0.originItemID == id })
        ) {
            for ref in refs { modelContext.delete(ref) }
        }
        if let carried = try? modelContext.fetch(
            FetchDescriptor<FieldReportItem>(predicate: #Predicate { $0.carriedFromItemID == id })
        ) {
            for other in carried { other.carriedFromItemID = nil }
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

/// `fetchAllRows` pages by `id`.
extension FieldReportItemRowDTO: Identifiable {}
