//
//  SyncStatus.swift
//  FA Tools
//
//  Every local model carries a sync status so the offline-first SyncService
//  knows what still needs to be pushed to Supabase. The app's UI never blocks
//  on this value - it's read by SyncService and by small "Draft" badges only.
//

import Foundation

enum SyncStatus: String, Codable {
    case pending
    case syncing
    case synced
    case failed
}

enum PhotoSlot: String, Codable, CaseIterable {
    case location
    case description
}

enum ItemStatus: String, Codable {
    case open
    case resolved
}
