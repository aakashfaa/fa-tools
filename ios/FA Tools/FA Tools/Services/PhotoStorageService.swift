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
import ImageIO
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
    ///
    /// Downscaled to `maxPixel` on the long edge before encoding: full-res 12MP
    /// captures were previously stored (and thus uploaded and exported)
    /// byte-for-byte, which is what produced 100MB+ reports. 2400px at q0.8 is
    /// still well beyond report print resolution.
    static func save(image: UIImage, maxPixel: CGFloat = 2400, quality: CGFloat = 0.8) throws -> String {
        // Encoded losslessly-ish here only as an intermediate carrier of full
        // pixel data into the ImageIO downsampler below, which does the actual
        // (single) lossy encode at `quality`.
        guard let originalData = image.jpegData(compressionQuality: 1.0) else {
            throw PhotoStorageError.encodingFailed
        }
        // Fall back to a plain re-encode at `quality` rather than to
        // `originalData`: the intermediate is q1.0 full-res, so falling back to
        // it would write a *larger* file than the old q0.85 behaviour did.
        let data = downsampledJPEG(data: originalData, maxPixel: maxPixel, quality: quality)
            ?? image.jpegData(compressionQuality: quality)
            ?? originalData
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

    /// Downsamples JPEG `data` to `maxPixel` on the long edge using ImageIO,
    /// which decodes directly to the thumbnail size instead of fully decoding
    /// a 12MP frame into memory the way `UIImage.draw` would.
    ///
    /// `kCGImageSourceCreateThumbnailWithTransform: true` is required: photos
    /// downloaded from Supabase Storage came from other clients and may carry
    /// an EXIF orientation tag, and without it they'd export rotated.
    nonisolated static func downsampledJPEG(data: Data, maxPixel: CGFloat, quality: CGFloat) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        let outputData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(outputData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let destinationOptions: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, thumbnail, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return outputData as Data
    }

    enum PhotoStorageError: Error {
        case encodingFailed
    }
}
