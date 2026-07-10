//
//  SupabaseManager.swift
//  FA Tools
//
//  Single shared SupabaseClient. Session storage is Keychain-backed (via the
//  SDK's KeychainLocalStorage) instead of UserDefaults - the old reference
//  app stored raw tokens in UserDefaults, which this deliberately avoids.
//
//  NOTE: requires the `Supabase` Swift Package (supabase-swift) to be added
//  to the target in Xcode - see SETUP.md.
//

import Foundation
import Supabase

enum SupabaseConfig {
    static let projectURL = URL(string: "https://gfopaidnirrtyvfmgqwi.supabase.co")!
    static let publishableKey = "sb_publishable_G8epwI4ExG_Xx0n3cQg1cw_R3lXnqip"
    static let assetsBucket = "field-report-assets"
}

enum SupabaseManager {
    static let client = SupabaseClient(
        supabaseURL: SupabaseConfig.projectURL,
        supabaseKey: SupabaseConfig.publishableKey,
        options: SupabaseClientOptions(
            auth: SupabaseClientOptions.AuthOptions(
                storage: KeychainLocalStorage(service: "com.faainc.FA-Tools.auth")
            )
        )
    )
}
