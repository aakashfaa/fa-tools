//
//  PhotoStorageService.swift
//  FA Tools
//
//  Captured photos are written to the app's private sandboxed storage - never
//  the Photos library/Camera Roll. This directory is excluded from iCloud
//  backup. Files are deleted once SyncService confirms they're durably
//  uploaded and already embedded in a generated report (see
//  FieldReportItemPhoto.isEligibleForLocalCleanup).
//

import Foundation
import UIKit

enum PhotoStorageService {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FieldReportPhotos", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var mutableDir = dir
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(resourceValues)
        return dir
    }()

    static func url(for fileName: String) -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// Saves a JPEG and returns its filename (to be stored on FieldReportItemPhoto.localFileName).
    static func save(image: UIImage, quality: CGFloat = 0.85) throws -> String {
        guard let data = image.jpegData(compressionQuality: quality) else {
            throw PhotoStorageError.encodingFailed
        }
        let fileName = "\(UUID().uuidString).jpg"
        try data.write(to: url(for: fileName), options: .atomic)
        return fileName
    }

    static func data(for fileName: String) throws -> Data {
        try Data(contentsOf: url(for: fileName))
    }

    static func delete(fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
    }

    enum PhotoStorageError: Error {
        case encodingFailed
    }
}
