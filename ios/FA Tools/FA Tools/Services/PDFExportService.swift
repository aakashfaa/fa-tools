//
//  PDFExportService.swift
//  FA Tools
//
//  PDF sibling of the .docx export. iOS has no .docx -> PDF converter (and
//  NSAttributedString's docx reader drops the template's tables/images), so
//  rather than maintain a second layout engine that could silently drift from
//  DocxTemplateBuilder, the PDF is rendered from ReportPreviewView's *own*
//  blocks via ImageRenderer: whatever the user just reviewed on screen is
//  literally what gets drawn onto the page.
//
//  Two consequences drive the shape of this file:
//
//  1. ImageRenderer is synchronous, so no `.task` in the rendered hierarchy ever
//     runs. Every raster the preview normally loads asynchronously has to be
//     resolved first - hence `resolveImages(for:)` and `ReportPreviewImages`.
//  2. ImageRenderer has no concept of a page break, so pagination is done here:
//     the caller hands over the preview as a list of atomic blocks, and blocks
//     are packed onto Letter pages whole instead of the whole document being
//     sliced blindly (which would cut through photos and item tables).
//

import CoreGraphics
import Supabase
import SwiftUI
import UIKit

/// Rasters resolved up-front for a report preview.
///
/// The live screen renders with `.unresolved` and keeps loading its own images in
/// `.task` as before; the PDF path passes a fully resolved bundle, since its
/// render pass can't await anything.
struct ReportPreviewImages {
    /// Keyed by `FieldReportItemPhoto.id`.
    var photos: [UUID: UIImage] = [:]
    /// True once loading has been attempted for everything in the report. Lets
    /// views distinguish "still loading" (spinner) from "genuinely unavailable"
    /// (note), which matters in a PDF where a spinner would print.
    var isResolved = false

    static let unresolved = ReportPreviewImages()
}

@MainActor
enum PDFExportService {
    /// US Letter in points, derived from the .docx spec's twips (20 twips = 1pt)
    /// so both exports come off the same paper.
    static let pageSize = CGSize(
        width: CGFloat(DocxLayout.pageWidth) / 20,
        height: CGFloat(DocxLayout.pageHeight) / 20
    )

    /// Left/right reuse the template's own margins. The vertical inset is just a
    /// printable margin - the .docx's much larger top margin only exists to
    /// reserve room for a running header this export doesn't draw.
    static let margins = UIEdgeInsets(
        top: 36,
        left: CGFloat(DocxLayout.marginLeftRight) / 20,
        bottom: 36,
        right: CGFloat(DocxLayout.marginLeftRight) / 20
    )

    /// The printable box: what a single page can hold.
    static var contentSize: CGSize {
        CGSize(
            width: pageSize.width - margins.left - margins.right,
            height: pageSize.height - margins.top - margins.bottom
        )
    }

    // MARK: - Rendering

    /// Renders `blocks` top to bottom into a paginated Letter-size PDF.
    ///
    /// `rasterizationScale` only affects content SwiftUI has to flatten (the
    /// item photos and location snippets); text and fills stay vector.
    static func pdfData(blocks: [AnyView], rasterizationScale: CGFloat = 2) -> Data? {
        guard !blocks.isEmpty else { return nil }
        let contentSize = contentSize
        guard contentSize.width > 0, contentSize.height > 0 else { return nil }

        let buffer = NSMutableData()
        guard let consumer = CGDataConsumer(data: buffer) else { return nil }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let pdf = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }

        for group in paginate(blocks: blocks, contentSize: contentSize, rasterizationScale: rasterizationScale) {
            draw(group: group, into: pdf, contentSize: contentSize, rasterizationScale: rasterizationScale)
        }
        pdf.closePDF()

        let data = buffer as Data
        return data.isEmpty ? nil : data
    }

    /// Greedily packs blocks onto pages, never splitting one across a page break.
    /// A block that can't fit a page even on its own gets a group to itself and
    /// is sliced by `draw(group:...)` - the only case where a break can land
    /// mid-content.
    private static func paginate(
        blocks: [AnyView],
        contentSize: CGSize,
        rasterizationScale: CGFloat
    ) -> [[AnyView]] {
        var groups: [[AnyView]] = []
        var current: [AnyView] = []
        var used: CGFloat = 0

        for block in blocks {
            let height = measuredHeight(of: block, width: contentSize.width, rasterizationScale: rasterizationScale)
            if height > contentSize.height {
                if !current.isEmpty {
                    groups.append(current)
                    current = []
                    used = 0
                }
                groups.append([block])
                continue
            }
            if !current.isEmpty, used + height > contentSize.height {
                groups.append(current)
                current = []
                used = 0
            }
            current.append(block)
            used += height
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    private static func measuredHeight(of block: AnyView, width: CGFloat, rasterizationScale: CGFloat) -> CGFloat {
        let renderer = ImageRenderer(content: block)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        // Only the laid-out size is wanted here, so the draw function the closure
        // receives is deliberately never called.
        var height: CGFloat = 0
        renderer.render(rasterizationScale: rasterizationScale) { size, _ in height = size.height }
        return height.isFinite ? max(0, height) : 0
    }

    /// Draws one packed group. Normally that's exactly one page; an oversized
    /// lone block is sliced into as many pages as it needs.
    ///
    /// Coordinates: a PDF `CGContext` has a bottom-left origin, and SwiftUI's
    /// render function lays the content out with its *top* edge at
    /// `y = contentHeight` of the current user space. So offsetting the origin by
    /// `boxBottom + (slice + 1) * boxHeight - contentHeight` puts the requested
    /// slice's top edge at the top of the printable box; for a single-page group
    /// that reduces to plain top alignment.
    private static func draw(
        group: [AnyView],
        into pdf: CGContext,
        contentSize: CGSize,
        rasterizationScale: CGFloat
    ) {
        let page = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(group.enumerated()), id: \.offset) { $0.element }
        }
        let renderer = ImageRenderer(content: page)
        renderer.proposedSize = ProposedViewSize(width: contentSize.width, height: nil)

        renderer.render(rasterizationScale: rasterizationScale) { renderedSize, drawContent in
            guard renderedSize.height.isFinite, renderedSize.height > 0 else { return }
            let boxBottom = pageSize.height - margins.top - contentSize.height
            let printableBox = CGRect(
                x: margins.left,
                y: boxBottom,
                width: contentSize.width,
                height: contentSize.height
            )
            let sliceCount = max(1, Int(ceil(renderedSize.height / contentSize.height)))

            for slice in 0..<sliceCount {
                pdf.beginPDFPage(nil)
                // PDF pages are transparent by default; the preview is a white
                // sheet, so paint one.
                pdf.setFillColor(UIColor.white.cgColor)
                pdf.fill(CGRect(origin: .zero, size: pageSize))

                pdf.saveGState()
                // Clip before translating: keeps the other slices - and any block
                // that overflows the box - out of the margins.
                pdf.clip(to: printableBox)
                pdf.translateBy(
                    x: margins.left,
                    y: boxBottom + CGFloat(slice + 1) * contentSize.height - renderedSize.height
                )
                drawContent(pdf)
                pdf.restoreGState()

                pdf.endPDFPage()
            }
        }
    }

    // MARK: - Image resolution

    /// Loads every raster the preview would otherwise fetch in a `.task`, so the
    /// synchronous render pass finds them already in hand.
    ///
    /// Photo bytes follow the same order of preference as the .docx builder's
    /// `imageData(for:)` - the offline-available local file first, then a Storage
    /// download for photos whose local copy has been purged - so the PDF embeds
    /// the same photos the .docx would.
    static func resolveImages(for report: FieldReport) async -> ReportPreviewImages {
        var images = ReportPreviewImages()
        images.isResolved = true

        for item in report.sortedItems {
            for photo in item.photos {
                if let image = await photoImage(for: photo) {
                    images.photos[photo.id] = image
                }
            }
        }

        return images
    }

    /// Same 1400px/q0.65 budget as the .docx builder's photo embed path - the
    /// PDF was raising the same full-res originals (up to ~6MB each) into the
    /// output the same way the .docx used to.
    private static func photoImage(for photo: FieldReportItemPhoto) async -> UIImage? {
        if let fileName = photo.localFileName,
           let data = try? PhotoStorageService.data(for: fileName) {
            let exportData = PhotoStorageService.downsampledJPEG(data: data, maxPixel: 1400, quality: 0.65) ?? data
            return UIImage(data: exportData)
        }
        if let storagePath = photo.storagePath,
           let data = try? await SupabaseManager.client.storage
               .from(SupabaseConfig.assetsBucket)
               .download(path: storagePath) {
            let exportData = PhotoStorageService.downsampledJPEG(data: data, maxPixel: 1400, quality: 0.65) ?? data
            return UIImage(data: exportData)
        }
        return nil
    }
}
