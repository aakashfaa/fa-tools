//
//  PhotoImageLoader.swift
//  FA Tools
//
//  On-screen image source for a FieldReportItemPhoto. Thumbnails used to read
//  only `photo.localFileName`, which is nil for every photo pulled from the
//  server (a collaborator's, or this user's own after a reinstall / account
//  switch) and becomes nil for this device's own photos once
//  SyncService.purgeEligibleLocalPhotos removes the uploaded file - both
//  rendered as a blank grey tile. Order of preference:
//
//  1. the local capture file (works offline, no network),
//  2. a copy previously downloaded into Caches/ (survives relaunches, but the
//     OS may evict it - it is always re-derivable from Storage),
//  3. Supabase Storage via `storagePath`, written to (2) on success.
//
//  Decoded thumbnails are kept in an in-memory NSCache keyed by photo + size,
//  and always downsampled with ImageIO so a strip of 2400px JPEGs never fully
//  decodes into memory. Export (DocxTemplateBuilder / PDFExportService) keeps
//  its own download path - it wants the original bytes, not a UIImage.
//

import Foundation
import ImageIO
import Supabase
import UIKit

enum PhotoImageLoader {
    private static let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        return cache
    }()

    /// One download per storage path even when a photo appears in several
    /// thumbnails at once (or a view re-runs its `.task`).
    private static var inFlight: [String: Task<Data?, Never>] = [:]
    /// Bumped by `removeAll`. A download started before an account switch
    /// finishes after the wipe; it must not write the previous account's
    /// photo back into the freshly emptied disk cache.
    private static var generation = 0

    static let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("RemotePhotoCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Downsampled image for display. `maxPixel` is the long edge in pixels
    /// (an 84pt tile at 3x wants ~250).
    static func thumbnail(for photo: FieldReportItemPhoto, maxPixel: CGFloat = 300) async -> UIImage? {
        // Everything read off the model up front: the photo may be deleted
        // while the download below is in flight, and a SwiftData model must
        // not be touched after that.
        let id = photo.id
        let localFileName = photo.localFileName
        let storagePath = photo.storagePath
        let key = "\(id.uuidString)-\(Int(maxPixel))" as NSString
        if let cached = memoryCache.object(forKey: key) { return cached }

        guard let data = await data(photoID: id, localFileName: localFileName, storagePath: storagePath) else {
            return nil
        }
        let image = await Task.detached(priority: .userInitiated) {
            downsample(data: data, maxPixel: maxPixel)
        }.value
        if let image { memoryCache.setObject(image, forKey: key) }
        return image
    }

    /// Full-resolution image (e.g. "Save to Photos"). Not memory-cached.
    static func fullImage(for photo: FieldReportItemPhoto) async -> UIImage? {
        let id = photo.id
        let localFileName = photo.localFileName
        let storagePath = photo.storagePath
        guard let data = await data(photoID: id, localFileName: localFileName, storagePath: storagePath) else {
            return nil
        }
        return UIImage(data: data)
    }

    /// The raster the PDF embeds: same 1400px / q0.65 budget as the .docx
    /// builder, kept JPEG-backed (`UIImage(data:)`) so the PDF can carry the
    /// compressed bytes instead of a raw bitmap. Download via the disk cache;
    /// the re-encode runs off the main actor.
    static func exportImage(for photo: FieldReportItemPhoto) async -> UIImage? {
        let id = photo.id
        let localFileName = photo.localFileName
        let storagePath = photo.storagePath
        guard let data = await data(photoID: id, localFileName: localFileName, storagePath: storagePath) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            let exportData = PhotoStorageService.downsampledJPEG(data: data, maxPixel: 1400, quality: 0.65) ?? data
            return UIImage(data: exportData)
        }.value
    }

    /// Drop every cached copy of one photo (it was deleted).
    static func evict(photoID: UUID) {
        try? FileManager.default.removeItem(at: diskURL(for: photoID))
        // NSCache can't enumerate keys; the sizes actually requested are few.
        for size in [300, 600, 1200] {
            memoryCache.removeObject(forKey: "\(photoID.uuidString)-\(size)" as NSString)
        }
    }

    /// Wipe everything - on account change, so the next account on this
    /// device can never be shown the previous one's downloaded photos.
    static func removeAll() {
        generation += 1
        memoryCache.removeAllObjects()
        inFlight.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Private

    private static func diskURL(for photoID: UUID) -> URL {
        cacheDirectory.appendingPathComponent("\(photoID.uuidString).jpg")
    }

    private static func data(photoID: UUID, localFileName: String?, storagePath: String?) async -> Data? {
        // File reads off the main actor (this type is main-actor isolated):
        // a strip of multi-MB JPEGs read synchronously stalls scrolling.
        let localURL = localFileName.map { PhotoStorageService.url(for: $0) }
        let diskURL = diskURL(for: photoID)
        let onDisk = await Task.detached(priority: .userInitiated) { () -> Data? in
            if let localURL, let data = try? Data(contentsOf: localURL) { return data }
            return try? Data(contentsOf: diskURL)
        }.value
        if let onDisk { return onDisk }
        guard let storagePath else { return nil }

        if let existing = inFlight[storagePath] {
            return await existing.value
        }
        let startedGeneration = generation
        let task = Task<Data?, Never> {
            guard let data = try? await SupabaseManager.client.storage
                .from(SupabaseConfig.assetsBucket)
                .download(path: storagePath) else { return nil }
            // Account switched meanwhile (removeAll): don't cache or return
            // the previous account's photo.
            guard startedGeneration == generation else { return nil }
            await Task.detached(priority: .utility) {
                try? data.write(to: diskURL, options: .atomic)
            }.value
            return data
        }
        inFlight[storagePath] = task
        let result = await task.value
        // Only clear our own entry - removeAll may have emptied the table and
        // a newer request for the same path may own the slot by now.
        if startedGeneration == generation { inFlight[storagePath] = nil }
        return result
    }

    /// ImageIO thumbnail decode. `WithTransform` honours EXIF orientation -
    /// photos from other clients may carry one (same reason as
    /// PhotoStorageService.downsampledJPEG).
    nonisolated private static func downsample(data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
