//
//  AuthService.swift
//  FA Tools
//
//  Thin wrapper around supabase-swift's auth client. The app's data layer
//  (SwiftData) works offline regardless of auth state - this only gates
//  whether SyncService can push/pull, and which screen RootView shows.
//

import Foundation
import Observation
import Supabase

@Observable
final class AuthService {
    enum State: Equatable {
        case loading
        case signedOut
        case signedIn(userID: UUID, email: String, fullName: String)
    }

    static let shared = AuthService()

    private(set) var state: State = .loading
    private var observeTask: Task<Void, Never>?

    private init() {
        observeTask = Task { await observeAuthState() }
    }

    private func observeAuthState() async {
        if let session = SupabaseManager.client.auth.currentSession {
            applySession(session)
        } else {
            state = .signedOut
        }

        for await (_, session) in SupabaseManager.client.auth.authStateChanges {
            if let session {
                applySession(session)
            } else {
                state = .signedOut
            }
        }
    }

    private func applySession(_ session: Session) {
        let user = session.user
        var fullName = user.email ?? "Field Report User"
        if case let .string(name)? = user.userMetadata["full_name"], !name.isEmpty {
            fullName = name
        }
        state = .signedIn(userID: user.id, email: user.email ?? "", fullName: fullName)
    }

    func signIn(email: String, password: String) async throws {
        _ = try await SupabaseManager.client.auth.signIn(email: email, password: password)
    }

    func signUp(email: String, password: String, fullName: String) async throws {
        _ = try await SupabaseManager.client.auth.signUp(
            email: email,
            password: password,
            data: ["full_name": .string(fullName)]
        )
    }

    /// Uses `.local` scope deliberately: a "Log Out" tap on this device should
    /// only end this device's session, not every session the user has open
    /// elsewhere (the `.global` default). supabase-swift clears the local
    /// Keychain session and fires the `.signedOut` auth-state event
    /// synchronously *before* attempting the network call to invalidate the
    /// session server-side, so this behaves correctly offline too: the local
    /// session is always gone (and RootView has already routed back to
    /// AuthView) even if the subsequent network request throws. Callers
    /// should still `try?` this, since the server-side half is best-effort.
    func signOut() async throws {
        try await SupabaseManager.client.auth.signOut(scope: .local)
    }

    var currentUserID: UUID? {
        if case .signedIn(let id, _, _) = state { return id }
        return nil
    }

    var currentUserEmail: String? {
        if case .signedIn(_, let email, _) = state { return email }
        return nil
    }

    var currentUserFullName: String? {
        if case .signedIn(_, _, let name) = state { return name }
        return nil
    }
}
