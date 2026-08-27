//
//  FloorPlanPinRenderer.swift
//  FA Tools
//
//  Loads a calibrated floor plan's rendered raster, with the same local-file
//  first / Storage-download second resolution order the pin placement screen
//  uses, and caches a downloaded copy locally so a second read works offline.
//
//  This used to also burn every pinned item's numbered marker into the whole
//  plan for a report-wide "SITE MAP" section. That section is gone: a line
//  item's location is shown as a small per-item snippet cropped around its own
//  pin instead (LocationSnippetRenderer), which is the only consumer left here.
//

import Foundation
import Supabase
import SwiftData
import UIKit

enum FloorPlanPinRenderer {
    /// Same resolution order as FloorPlanPinPlacementView.loadImageIfNeeded:
    /// the offline-available local copy first, then Storage.
    ///
    /// Deliberately not private: LocationSnippetRenderer needs the identical
    /// load-and-cache behaviour (same local file, same download, same
    /// write-back), and a second copy of it would be a second way for the
    /// cache to be populated - or not populated - for the same plan.
    static func loadRaster(floorPlan: ProjectFloorPlan) async -> UIImage? {
        if let fileName = floorPlan.localRenderedImageFileName,
           let image = FloorPlanStorageService.loadImage(fileName: fileName) {
            return image
        }
        guard let path = floorPlan.renderedImagePath else { return nil }
        guard let data = try? await SupabaseManager.client.storage
            .from(SupabaseConfig.assetsBucket)
            .download(path: path),
              let image = UIImage(data: data) else {
            return nil
        }
        // Cache locally so a second preview/export (and offline pin placement)
        // doesn't re-download. Model mutation is hopped to the main actor
        // because that's where the app's ModelContext lives.
        if let savedFileName = try? FloorPlanStorageService.saveImageData(data) {
            await MainActor.run {
                floorPlan.localRenderedImageFileName = savedFileName
                try? floorPlan.modelContext?.save()
            }
        }
        return image
    }
}
