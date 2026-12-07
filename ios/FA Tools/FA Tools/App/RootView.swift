//
//  RootView.swift
//  FA Tools
//

import SwiftData
import SwiftUI

struct RootView: View {
    private var auth = AuthService.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch auth.state {
            case .loading:
                ProgressView()
            case .signedOut:
                AuthView()
            case .signedIn(let userID, _, _):
                SignedInGate(userID: userID)
            }
        }
        .animation(.default, value: auth.state)
        // Returning to the app is when a user expects to see what teammates
        // did meanwhile (and when an invite accepted elsewhere should show up).
        // Cheap no-op when offline / signed out, and coalesced with any pass
        // already running.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                SyncService.shared.triggerSync()
            }
        }
    }
}

/// Holds back ProjectsListView until SyncService has checked whether a
/// *different* account was signed in last and, if so, wiped its local data.
/// This used to run in ProjectsListView's own `.task`, i.e. after the list had
/// already rendered the previous account's projects from SwiftData - and any
/// row tapped in that window belonged to someone else. Keyed by user id, so
/// switching accounts inside one app session goes through the gate again.
private struct SignedInGate: View {
    let userID: UUID
    @Environment(\.modelContext) private var modelContext
    @State private var preparedUserID: UUID?

    var body: some View {
        if preparedUserID == userID {
            ProjectsListView()
        } else {
            ProgressView()
                .task(id: userID) {
                    await SyncService.shared.prepareLocalData(for: userID, modelContext: modelContext)
                    preparedUserID = userID
                }
        }
    }
}
