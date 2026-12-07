//
//  ReportPhotoLayout.swift
//  FA Tools
//
//  The one description of how item photos are laid out on the printed report,
//  shared by ReportPreviewView (and therefore the PDF, which renders the
//  preview) and DocxTemplateBuilder, so the two exports break photos into the
//  same rows.
//
//  Photos are sized by HEIGHT, not width. Every photo in a report prints at the
//  same height (chosen by the report's ReportPhotoSize); each one's width then
//  follows from its own aspect ratio, and photos flow left-to-right into rows
//  like a contact sheet. The old width-based layout stretched a lone photo
//  across the whole description column - ~5in wide and ~4in tall - which is
//  what pushed items so far apart and left half-empty pages behind them.
//
//  All measurements are fractions of the item's inner width ("U"), so the same
//  packing comes out on a phone screen, a Letter-size PDF and a .docx table.
//

import CoreGraphics
import Foundation
import ImageIO

/// Per-report photo print size, picked on the preview screen.
enum ReportPhotoSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    /// How many standard 4:3 landscape photos fit across one row of the
    /// description column at this size.
    var landscapePhotosPerRow: Int {
        switch self {
        case .small: return 4
        case .medium: return 3
        case .large: return 2
        }
    }

    /// Printed photo height as a fraction of U, derived so exactly
    /// `landscapePhotosPerRow` 4:3 photos (plus gaps) fill the description column.
    var heightFraction: CGFloat {
        let n = CGFloat(landscapePhotosPerRow)
        let rowWidth = ReportPhotoLayout.descriptionColumnFraction - ReportPhotoLayout.gapFraction * (n - 1)
        return (rowWidth / n) * 0.75
    }
}

enum ReportPhotoLayout {
    /// Usable width of the description column when the item also has a
    /// location column (fraction of U). Slightly under the nominal 80% so the
    /// .docx cell, which loses its left/right cell margins, still fits a full row.
    static let descriptionColumnFraction: CGFloat = 0.78
    /// Usable width of the description column when the item has no location
    /// column and the photos get the whole row.
    static let fullWidthColumnFraction: CGFloat = 0.98
    /// Horizontal gap between photos in a row (fraction of U).
    static let gapFraction: CGFloat = 0.008

    /// Fallback when a photo's pixel size can't be read yet.
    static let defaultAspectRatio: CGFloat = 4.0 / 3.0

    static func columnFraction(showsLocationColumn: Bool) -> CGFloat {
        showsLocationColumn ? descriptionColumnFraction : fullWidthColumnFraction
    }

    /// Greedy row packing: photos keep their order and go onto the current row
    /// while they fit at `size`'s height; a photo too wide to fit even alone (a
    /// panorama) gets a row to itself and is scaled down by the renderer.
    ///
    /// - Returns: index groups into `aspectRatios`, one per printed row.
    static func rows(
        aspectRatios: [CGFloat],
        size: ReportPhotoSize,
        columnFraction: CGFloat
    ) -> [[Int]] {
        let height = size.heightFraction
        var rows: [[Int]] = []
        var current: [Int] = []
        var used: CGFloat = 0
        for (index, aspect) in aspectRatios.enumerated() {
            let width = height * sanitized(aspect)
            let needed = current.isEmpty ? width : used + gapFraction + width
            if !current.isEmpty, needed > columnFraction + 0.0001 {
                rows.append(current)
                current = [index]
                used = width
            } else {
                current.append(index)
                used = needed
            }
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    /// Widths (fractions of U) and the shared height for one packed row,
    /// shrunk uniformly if the row is wider than the column (lone panorama).
    static func rowGeometry(
        aspectRatios: [CGFloat],
        size: ReportPhotoSize,
        columnFraction: CGFloat
    ) -> (widths: [CGFloat], height: CGFloat) {
        var height = size.heightFraction
        var widths = aspectRatios.map { height * sanitized($0) }
        let total = widths.reduce(0, +) + gapFraction * CGFloat(max(widths.count - 1, 0))
        if total > columnFraction, total > 0 {
            let scale = columnFraction / total
            height *= scale
            widths = widths.map { $0 * scale }
        }
        return (widths, height)
    }

    static func sanitized(_ aspect: CGFloat) -> CGFloat {
        aspect.isFinite && aspect > 0.05 ? aspect : defaultAspectRatio
    }

    // MARK: - Aspect ratios without decoding

    nonisolated(unsafe) private static var aspectCache: [String: CGFloat] = [:]
    private static let cacheLock = NSLock()

    /// Width/height of a locally stored photo, read from the file header only
    /// (no full decode), with EXIF orientation applied. Nil when there is no
    /// readable local file. Cached per file name - a stored photo's bytes never
    /// change under the same name.
    static func aspectRatio(ofLocalFile fileName: String) -> CGFloat? {
        cacheLock.lock()
        if let cached = aspectCache[fileName] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let url = PhotoStorageService.url(for: fileName)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0
        else { return nil }
        // EXIF orientations 5-8 are quarter turns: the displayed image is
        // height x width.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let aspect = orientation >= 5 ? height / width : width / height

        cacheLock.lock()
        aspectCache[fileName] = aspect
        cacheLock.unlock()
        return aspect
    }
}
