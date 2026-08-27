//
//  ProjectsListView.swift
//  FA Tools
//

import SwiftData
import SwiftUI

struct ProjectsListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Project.createdAt, order: .reverse) private var projects: [Project]
    @State private var showingNewProject = false
    @State private var showingAccount = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            NavigationStack {
                List {
                    ForEach(projects) { project in
                        NavigationLink(destination: ReportsListView(project: project)) {
                            ProjectRow(project: project)
                        }
                    }
                }
                .listStyle(.plain)
                .navigationTitle("Projects")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingNewProject = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                    }
                }
                .overlay {
                    if projects.isEmpty {
                        ContentUnavailableView(
                            "No Projects Yet",
                            systemImage: "building.2",
                            description: Text("Tap + to set up your first project.")
                        )
                    }
                }
                .sheet(isPresented: $showingNewProject) {
                    ProjectFormView()
                }
            }

            AccountBubbleButton {
                showingAccount = true
            }
            .padding(.trailing, 20)
            .padding(.bottom, 20)
        }
        .sheet(isPresented: $showingAccount) {
            AccountSheetView()
        }
        .tint(FAColor.accentOrange)
        // First screen shown after signing in, and therefore the first moment a
        // switched account could touch the previous one's leftover local data -
        // see SyncService.discardLocalDataIfAccountChanged.
        .task {
            SyncService.shared.discardLocalDataIfAccountChanged(modelContext: modelContext)
        }
    }
}

/// Small floating circular button, pinned bottom-trailing, showing the signed-in
/// user's initials. Tapping it surfaces account details + a way to log out -
/// there's otherwise no logout affordance anywhere in the app.
private struct AccountBubbleButton: View {
    let action: () -> Void

    private var initials: String {
        AccountInitials.forCurrentUser()
    }

    var body: some View {
        Button(action: action) {
            Text(initials)
                .font(FATextStyle.cardTitle)
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(FAColor.accentOrange)
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
        }
        .accessibilityLabel("Account")
    }
}

/// Compact sheet showing the signed-in user's identity and a log-out action.
/// Works offline: identity comes from `AuthService`'s already-restored local
/// session, and signing out only clears local state + best-effort notifies the
/// server (see `AuthService.signOut()`).
private struct AccountSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isSigningOut = false

    private var fullName: String {
        AuthService.shared.currentUserFullName ?? "Field Report User"
    }

    private var email: String {
        AuthService.shared.currentUserEmail ?? ""
    }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 12) {
                Text(AccountInitials.forCurrentUser())
                    .font(FAFont.montserrat(22, .bold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(FAColor.accentOrange)
                    .clipShape(Circle())

                VStack(spacing: 2) {
                    Text(fullName)
                        .font(FATextStyle.cardTitle)
                        .foregroundStyle(FAColor.navy)
                    if !email.isEmpty {
                        Text(email)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.midGray)
                    }
                }
            }
            .padding(.top, 28)

            Button(role: .destructive) {
                isSigningOut = true
                Task {
                    try? await AuthService.shared.signOut()
                    // RootView reacts to AuthService.state and swaps to AuthView
                    // on its own; dismissing here just tidies up this sheet.
                    dismiss()
                }
            } label: {
                if isSigningOut {
                    ProgressView()
                } else {
                    Text("Log Out")
                }
            }
            .buttonStyle(FAPrimaryButtonStyle(isDestructive: true))
            .disabled(isSigningOut)
            .padding(.horizontal, 20)

            Spacer(minLength: 0)
        }
        .presentationDetents([.height(280)])
        .presentationDragIndicator(.visible)
    }
}

/// Shared initials logic for the account bubble + its sheet: first letter of
/// the first and last word of the full name, uppercased, falling back to the
/// first letter of the email if the name is empty.
private enum AccountInitials {
    static func forCurrentUser() -> String {
        let name = (AuthService.shared.currentUserFullName ?? "").trimmingCharacters(in: .whitespaces)
        let words = name.split(separator: " ").filter { !$0.isEmpty }
        if let first = words.first?.first, let last = words.last?.first, words.count > 1 {
            return "\(first)\(last)".uppercased()
        }
        if let first = words.first?.first {
            return String(first).uppercased()
        }
        if let emailFirst = AuthService.shared.currentUserEmail?.first {
            return String(emailFirst).uppercased()
        }
        return "?"
    }
}

private struct ProjectRow: View {
    let project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(project.name)
                .font(FATextStyle.cardTitle)
                .foregroundStyle(FAColor.navy)
            HStack(spacing: 8) {
                if let number = project.number, !number.isEmpty {
                    Text("#\(number)")
                }
                if let client = project.clientName, !client.isEmpty {
                    Text("· \(client)")
                }
            }
            .font(FATextStyle.caption)
            .foregroundStyle(FAColor.midGray)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    ProjectsListView()
        .modelContainer(AppModelContainer.make())
}
