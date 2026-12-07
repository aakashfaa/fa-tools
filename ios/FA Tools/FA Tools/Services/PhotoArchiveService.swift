//
//  PhotoArchiveService.swift
//  FA Tools
//
//  Photos taken with the in-app camera are never in the Camera Roll by default,
//  and deleting one from an item removes its only copy. This keeps an
//  independent per-user copy (Application Support/PhotoArchive/<userID>/) that
//  the "My Photos" gallery reads, so an accidental delete is recoverable. Files
//  are excluded from iCloud backup and pruned after `retentionDays`.
//
//  Capture date is encoded in the file name ("<epochMillis>-<uuid>.jpg") so
//  listing never has to open a file or trust filesystem dates.
//

import Foundation
import ImageIO
import Photos
import UIKit

struct ArchivedPhoto: Identifiable, Hashable {
    let url: URL
    let date: Date
    var id: String { url.lastPathComponent }
}

enum PhotoPreferences {
    /// UserDefaults key behind the account sheet's "Save photos to Camera Roll" toggle (default OFF).
    static let saveToCameraRollKey = "savePhotosToCameraRoll"
    static var saveToCameraRoll: Bool { UserDefaults.standard.bool(forKey: saveToCameraRollKey) }
}

/// `nonisolated`: the archive is plain file I/O plus a JPEG re-encode of a
/// full-resolution shot, far too slow to run on the main actor for a burst of
/// camera photos. Only `recordCameraCapture` (which reads the signed-in user)
/// is main-actor.
nonisolated enum PhotoArchiveService {
    static let retentionDays = 90

    private static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PhotoArchive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var mutable = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
        return dir
    }()

    private static func directory(for userID: UUID) -> URL {
        let dir = root.appendingPathComponent(userID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Single entry point for in-app camera shots (not snippets, not library imports):
    /// archives each image and, if the user opted in, also adds it to the Camera Roll.
    @MainActor
    static func recordCameraCapture(_ images: [UIImage]) {
        guard !images.isEmpty else { return }
        if let userID = AuthService.shared.currentUserID {
            Task.detached(priority: .utility) {
                for image in images { archive(image, userID: userID) }
                pruneExpired(for: userID)
            }
        }
        if PhotoPreferences.saveToCameraRoll {
            Task { for image in images { _ = await PhotoLibrarySaver.save(image) } }
        }
    }

    static func archive(_ image: UIImage, userID: UUID) {
        guard let full = image.jpegData(compressionQuality: 1.0) else { return }
        // Same downsample/encode as item photos (~2400px, q0.8).
        let data = PhotoStorageService.downsampledJPEG(data: full, maxPixel: 2400, quality: 0.8)
            ?? image.jpegData(compressionQuality: 0.8) ?? full
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        let url = directory(for: userID).appendingPathComponent("\(millis)-\(UUID().uuidString).jpg")
        try? data.write(to: url, options: .atomic)
    }

    /// Newest first.
    static func photos(for userID: UUID) -> [ArchivedPhoto] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory(for: userID), includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> ArchivedPhoto? in
            guard url.pathExtension == "jpg",
                  let millis = Int64(url.lastPathComponent.prefix(while: { $0 != "-" })) else { return nil }
            return ArchivedPhoto(url: url, date: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
        }
        .sorted { $0.date > $1.date }
    }

    static func pruneExpired(for userID: UUID) {
        let cutoff = Date().addingTimeInterval(-TimeInterval(retentionDays) * 86_400)
        for photo in photos(for: userID) where photo.date < cutoff {
            try? FileManager.default.removeItem(at: photo.url)
        }
    }

    static func delete(_ photo: ArchivedPhoto) {
        try? FileManager.default.removeItem(at: photo.url)
    }

    static func deleteAll(for userID: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(userID.uuidString, isDirectory: true))
    }

    /// Privacy: when a different account signs in on this device, drop everyone else's archive.
    static func deleteArchives(otherThan userID: UUID) {
        let keep = userID.uuidString
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs where dir.lastPathComponent != keep {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// ImageIO thumbnail straight from disk, so a grid never full-decodes 2400px JPEGs.
    nonisolated static func thumbnail(for url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Add-only Photos saving with a result the UI can report.
///
/// `nonisolated`: `performChanges` runs its block on a Photos background queue,
/// and under this target's MainActor-by-default isolation a closure written
/// in a main-actor function is main-actor isolated - a runtime isolation trap.
nonisolated enum PhotoLibrarySaver {
    static func save(_ image: UIImage) async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            return true
        } catch {
            return false
        }
    }

    static func failureMessage() -> String {
        "Couldn't save to Photos. Allow Photos access for FA Tools in Settings."
    }
}
