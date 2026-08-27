//
//  ProjectMembersView.swift
//  FA Tools
//
//  Roster + invite/remove for `project_members` (see ProjectMembersService -
//  deliberately not cached in SwiftData, so this screen requires connectivity
//  and simply reports failure rather than falling back to stale data).
//

import SwiftUI

struct ProjectMembersView: View {
    let project: Project

    @State private var members: [ProjectMembersService.Member] = []
    @State private var isOwner = false
    @State private var loadFailed = false
    @State private var inviteEmail = ""
    @State private var isInviting = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if isOwner {
                Section {
                    HStack {
                        TextField("Email address", text: $inviteEmail)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.emailAddress)
                        Button("Invite") {
                            Task { await invite() }
                        }
                        .disabled(isInviting || inviteEmail.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                    }
                } footer: {
                    Text("Invite a teammate by email. If they already have an FA Tools account, they get access immediately; otherwise access unlocks the moment they sign up with this email.")
                }
            }

            Section {
                ForEach(members) { member in
                    MemberRow(member: member)
                        .swipeActions {
                            if isOwner {
                                Button(role: .destructive) {
                                    Task { await remove(member) }
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                }
            } footer: {
                Text("Everyone listed here can view and edit this project's reports.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("People with Access")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if loadFailed {
                ContentUnavailableView(
                    "Couldn't Load",
                    systemImage: "wifi.slash",
                    description: Text("Couldn't load — check your connection.")
                )
            }
        }
        .task {
            await load()
        }
    }

    private func load() async {
        loadFailed = false
        do {
            let loadedMembers = try await ProjectMembersService.shared.members(projectID: project.id)
            var owner = false
            if let userID = AuthService.shared.currentUserID {
                owner = try await ProjectMembersService.shared.isOwner(projectID: project.id, userID: userID)
            }
            members = loadedMembers
            isOwner = owner
        } catch {
            loadFailed = true
        }
    }

    private func invite() async {
        guard let userID = AuthService.shared.currentUserID else { return }
        let email = inviteEmail.trimmingCharacters(in: .whitespaces)
        guard !email.isEmpty else { return }
        isInviting = true
        errorMessage = nil
        defer { isInviting = false }
        do {
            try await ProjectMembersService.shared.invite(email: email, projectID: project.id, invitedBy: userID)
            inviteEmail = ""
            await load()
        } catch {
            errorMessage = "Couldn't send invite — check your connection."
        }
    }

    private func remove(_ member: ProjectMembersService.Member) async {
        errorMessage = nil
        do {
            try await ProjectMembersService.shared.remove(memberID: member.id)
            await load()
        } catch {
            errorMessage = "Couldn't remove member — check your connection."
        }
    }
}

private struct MemberRow: View {
    let member: ProjectMembersService.Member

    private var displayName: String {
        if let fullName = member.fullName, !fullName.isEmpty {
            return fullName
        }
        return member.email
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(displayName)
                    .font(FATextStyle.cardTitle)
                    .foregroundStyle(FAColor.navy)
                if member.fullName != nil, !member.fullName!.isEmpty {
                    Text(member.email)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(member.role.capitalized)
                    .font(FATextStyle.label)
                    .foregroundStyle(FAColor.navy)
                Text(member.status.capitalized)
                    .font(FATextStyle.caption)
                    .foregroundStyle(member.status == "active" ? .green : FAColor.accentOrange)
            }
        }
        .padding(.vertical, 6)
    }
}
