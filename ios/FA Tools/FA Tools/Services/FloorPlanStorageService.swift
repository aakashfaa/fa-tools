//
//  FloorPlanStorageService.swift
//  FA Tools
//
//  Local storage for floor plan assets - a dedicated sibling to
//  PhotoStorageService (same private sandboxed, iCloud-backup-excluded
//  Application Support pattern) but in its own subdirectory, since floor
//  plans are conceptually reference material rather than captured site
//  photos. Unlike photos, local floor plan files are NOT purged after
//  upload/export - the user needs them available offline indefinitely for
//  calibration and pin placement (see SyncService, which deliberately has no
//  purge pass for this directory).
//

import Foundation
import UIKit

enum FloorPlanStorageService {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FloorPlans", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var mutableDir = dir
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(resourceValues)
        return dir
    }()

    struct SavedImage {
        let fileName: String
        /// True pixel dimensions of the saved bitmap (not points) - see note below.
        let pixelSize: CGSize
    }

    static func url(for fileName: String) -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// Saves the raw bytes of an uploaded PDF as-is.
    static func saveSourcePDF(data: Data) throws -> String {
        let fileName = "\(UUID().uuidString).pdf"
        try data.write(to: url(for: fileName), options: .atomic)
        return fileName
    }

    /// Encodes `image` as PNG and saves it. Re-decodes the written data before
    /// reporting `pixelSize` so the reported dimensions are always the true
    /// bitmap pixel count: `UIImage(data:)` always reports `.scale == 1`, so
    /// `.size` on that round-tripped image equals raw pixels with no
    /// @2x/@3x ambiguity (unlike the source `image`, whose `.scale` depends on
    /// how it was produced - e.g. PDFPage.thumbnail(of:for:) or a photo asset).
    @discardableResult
    static func saveRenderedImage(_ image: UIImage) throws -> SavedImage {
        guard let data = image.pngData(), let normalized = UIImage(data: data) else {
            throw FloorPlanStorageError.encodingFailed
        }
        let fileName = "\(UUID().uuidString).png"
        try data.write(to: url(for: fileName), options: .atomic)
        return SavedImage(fileName: fileName, pixelSize: normalized.size)
    }

    /// Saves already-encoded image bytes (e.g. downloaded from Storage) as a PNG file.
    static func saveImageData(_ data: Data) throws -> String {
        let fileName = "\(UUID().uuidString).png"
        try data.write(to: url(for: fileName), options: .atomic)
        return fileName
    }

    static func data(for fileName: String) throws -> Data {
        try Data(contentsOf: url(for: fileName))
    }

    static func loadImage(fileName: String) -> UIImage? {
        UIImage(contentsOfFile: url(for: fileName).path)
    }

    static func delete(fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
    }

    enum FloorPlanStorageError: Error {
        case encodingFailed
    }
}
