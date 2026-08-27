//
//  ProjectNumberingService.swift
//  FA Tools
//
//  Direct-to-Supabase, no SwiftData caching - same rationale as
//  ProjectMembersService. `projects.next_report_number` is a server-side
//  counter owned by the `assign_report_number()` BEFORE INSERT trigger on
//  `field_reports`: the trigger increments it and hands the previous value to
//  the new row. Mirroring it locally would mean two writers racing over one
//  counter, so this screen reads and writes it live and simply reports failure
//  when offline. RLS (`projects_update_owner`) already enforces that only an
//  active project owner can persist a change.
//

import Foundation
import Supabase

@MainActor
final class ProjectNumberingService {
    static let shared = ProjectNumberingService()
    private init() {}

    private struct NextReportNumberDTO: Decodable {
        var nextReportNumber: Int

        enum CodingKeys: String, CodingKey {
            case nextReportNumber = "next_report_number"
        }
    }

    /// Reads the project's current `next_report_number` - i.e. the number the
    /// NEXT new report in this project will receive if none is manually
    /// overridden. Live read, no local cache.
    func nextReportNumber(projectID: UUID) async throws -> Int {
        let row: NextReportNumberDTO = try await SupabaseManager.client
            .from("projects")
            .select("next_report_number")
            .eq("id", value: projectID)
            .single()
            .execute()
            .value
        return row.nextReportNumber
    }

    enum NumberingError: LocalizedError {
        case alreadyUsed(highest: Int)

        var errorDescription: String? {
            switch self {
            case .alreadyUsed(let highest):
                return "This project already has a report numbered \(highest). Pick \(highest + 1) or higher."
            }
        }
    }

    /// Sets `next_report_number`. Does not touch any already-created report's
    /// number - only affects reports created after this call.
    ///
    /// Rejects any value at or below the highest number already handed out.
    /// `assign_report_number()` reads this counter blindly, so winding it back
    /// makes the trigger re-issue a number that exists, and the resulting
    /// `field_reports_project_report_number_key` violation kills that report's
    /// sync permanently rather than failing here, in front of the person who
    /// caused it. The check is read-then-write rather than atomic, which is
    /// fine: only the project owner can reach this screen, and a report created
    /// in the gap simply moves the floor up for the next attempt.
    func setNextReportNumber(_ value: Int, projectID: UUID) async throws {
        if let highest = try await highestAssignedReportNumber(projectID: projectID), value <= highest {
            throw NumberingError.alreadyUsed(highest: highest)
        }
        try await SupabaseManager.client
            .from("projects")
            .update(["next_report_number": value])
            .eq("id", value: projectID)
            .execute()
    }

    private struct ReportNumberDTO: Decodable {
        var reportNumber: Int?

        enum CodingKeys: String, CodingKey {
            case reportNumber = "report_number"
        }
    }

    private func highestAssignedReportNumber(projectID: UUID) async throws -> Int? {
        let rows: [ReportNumberDTO] = try await SupabaseManager.client
            .from("field_reports")
            .select("report_number")
            .eq("project_id", value: projectID)
            .not("report_number", operator: .is, value: "null")
            .order("report_number", ascending: false)
            .limit(1)
            .execute()
            .value
        return rows.first?.reportNumber
    }
}
