//
//  FA_ToolsApp.swift
//  FA Tools
//
//  Created by Aakash Mukherjee on 09/07/26.
//

import SwiftData
import SwiftUI

@main
struct FA_ToolsApp: App {
    private let modelContainer = AppModelContainer.make()

    init() {
        FontRegistrar.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modelContainer(modelContainer)
                .tint(FAColor.accentOrange)
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    KeyboardDismissInstaller.installOnKeyWindow()
                }
                .task {
                    SyncService.shared.configure(modelContext: modelContainer.mainContext)
                }
        }
    }
}
