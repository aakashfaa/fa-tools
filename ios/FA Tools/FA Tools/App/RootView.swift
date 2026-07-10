//
//  RootView.swift
//  FA Tools
//

import SwiftUI

struct RootView: View {
    private var auth = AuthService.shared

    var body: some View {
        Group {
            switch auth.state {
            case .loading:
                ProgressView()
            case .signedOut:
                AuthView()
            case .signedIn:
                ProjectsListView()
            }
        }
        .animation(.default, value: auth.state)
    }
}
