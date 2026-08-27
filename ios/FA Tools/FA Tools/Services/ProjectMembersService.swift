//
//  ProjectMembersService.swift
//  FA Tools
//
//  Direct-to-Supabase, no SwiftData caching - unlike every other entity in
//  this app, `project_members` is intentionally NOT mirrored locally. This is
//  an access-control list: staleness here is actively harmful (a removed
//  member should lose access immediately, not whenever the device next
//  syncs), and the dataset per project is tiny, so there's no offline-first
//  case to make. RLS on the table already enforces that only a member can
//  see the roster and only an owner can invite/remove.
//

import Foundation
import Supabase

@MainActor
final class ProjectMembersService {
    static let shared = ProjectMembersService()
    private init() {}

    struct Member: Identifiable, Equatable {
        let id: UUID
        let userID: UUID?
        let email: String
        let fullName: String?
        let role: String   // "owner" | "member"
        let status: String // "active" | "invited"
    }

    private struct MemberInsertDTO: Encodable {
        var projectId: UUID
        var invitedEmail: String
        var role: String
        var status: String
        var invitedBy: UUID

        enum CodingKeys: String, CodingKey {
            case projectId = "project_id"
            case invitedEmail = "invited_email"
            case role
            case status
            case invitedBy = "invited_by"
        }
    }

    private struct MemberRoleDTO: Decodable {
        var role: String
    }

    func members(projectID: UUID) async throws -> [Member] {
        let rows: [ProjectMemberRowDTO] = try await SupabaseManager.client
            .from("project_members")
            .select("id, user_id, invited_email, role, status, profiles:user_id(email, full_name)")
            .eq("project_id", value: projectID)
            .execute()
            .value
        return rows.map { row in
            Member(
                id: row.id,
                userID: row.userId,
                email: row.profile?.email ?? row.invitedEmail ?? "",
                fullName: row.profile?.fullName,
                role: row.role,
                status: row.status
            )
        }
    }

    func invite(email: String, projectID: UUID, invitedBy: UUID) async throws {
        let dto = MemberInsertDTO(
            projectId: projectID,
            invitedEmail: email.lowercased(),
            role: "member",
            status: "invited",
            invitedBy: invitedBy
        )
        try await SupabaseManager.client
            .from("project_members")
            .insert(dto)
            .execute()
    }

    func remove(memberID: UUID) async throws {
        try await SupabaseManager.client
            .from("project_members")
            .delete()
            .eq("id", value: memberID)
            .execute()
    }

    func isOwner(projectID: UUID, userID: UUID) async throws -> Bool {
        let rows: [MemberRoleDTO] = try await SupabaseManager.client
            .from("project_members")
            .select("role")
            .eq("project_id", value: projectID)
            .eq("user_id", value: userID)
            .eq("status", value: "active")
            .execute()
            .value
        return rows.contains { $0.role == "owner" }
    }
}
