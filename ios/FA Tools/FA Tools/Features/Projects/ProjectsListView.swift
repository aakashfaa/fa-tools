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
        NavigationStack {
            List {
                ForEach(projects) { project in
                    NavigationLink(destination: ReportsListView(project: project)) {
                        ProjectRow(project: project)
                    }
                }
            }
            .listStyle(.plain)
            // Pull to refresh runs a real sync pass and holds the spinner until
            // it finishes - new memberships and teammates' changes otherwise only
            // arrive on the next opportunistic pass.
            .refreshable {
                await SyncService.shared.syncNow()
            }
            .navigationTitle("Projects")
            // The account button lives in THIS screen's toolbar (not floated
            // over the whole NavigationStack as before), so it only appears on
            // the Projects home page and disappears on every pushed screen.
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    AccountToolbarButton {
                        showingAccount = true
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
            // New project is the primary action on this screen, so it gets the
            // big thumb-reachable floating button. Attached to the List, so it
            // also stays on the home page only.
            .overlay(alignment: .bottomTrailing) {
                NewProjectFloatingButton {
                    showingNewProject = true
                }
                .padding(.trailing, 20)
                .padding(.bottom, 20)
            }
            .sheet(isPresented: $showingNewProject) {
                ProjectFormView()
            }
        }
        .sheet(isPresented: $showingAccount) {
            AccountSheetView()
        }
        .tint(FAColor.accentOrange)
        // The account-change wipe runs before this view exists - see
        // RootView's SignedInGate / SyncService.prepareLocalData.
    }
}

/// Toolbar button showing the signed-in user's initials. Tapping it surfaces
/// account details, My Photos, the Camera Roll setting and log out - there's
/// otherwise no logout affordance anywhere in the app.
private struct AccountToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(AccountInitials.forCurrentUser())
                .font(FAFont.montserrat(13, .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(FAColor.accentOrange)
                .clipShape(Circle())
        }
        .accessibilityLabel("Account")
    }
}

/// Floating circular "+" pinned bottom-trailing on the Projects list.
private struct NewProjectFloatingButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(FAColor.accentOrange)
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
        }
        .accessibilityLabel("New project")
    }
}

/// Compact sheet showing the signed-in user's identity and a log-out action.
/// Works offline: identity comes from `AuthService`'s already-restored local
/// session, and signing out only clears local state + best-effort notifies the
/// server (see `AuthService.signOut()`).
private struct AccountSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isSigningOut = false
    @State private var showingMyPhotos = false
    @AppStorage(PhotoPreferences.saveToCameraRollKey) private var saveToCameraRoll = false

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

            VStack(spacing: 12) {
                Button { showingMyPhotos = true } label: {
                    HStack {
                        Label("My Photos", systemImage: "photo.on.rectangle")
                            .font(FATextStyle.bodyBold)
                            .foregroundStyle(FAColor.navy)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(FAColor.midGray)
                    }
                }
                Divider()
                Toggle(isOn: $saveToCameraRoll) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save photos to Camera Roll").font(FATextStyle.bodyBold).foregroundStyle(FAColor.navy)
                        Text("Photos taken in the app are also saved to your library.")
                            .font(FATextStyle.caption).foregroundStyle(FAColor.midGray)
                    }
                }
                .tint(FAColor.accentOrange)
            }
            .padding(.horizontal, 20)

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
        .sheet(isPresented: $showingMyPhotos) { PhotoGalleryView() }
        .presentationDetents([.height(430)])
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
