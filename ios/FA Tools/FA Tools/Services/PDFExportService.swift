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
//     the caller hands over the preview as a list of blocks (`PDFBlock`), and
//     they are packed onto Letter pages instead of the whole document being
//     sliced blindly (which would cut through photos and item tables). Most
//     blocks are atomic; a line item is splittable *between its photo rows*,
//     so a long item flows onto the next page under a "(cont.)" header rather
//     than either jumping whole to the next page (leaving a big gap behind)
//     or being sliced through a photo.
//

import CoreGraphics
import OSLog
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

/// One piece of the document as the paginator sees it.
enum PDFBlock {
    /// Kept whole on one page whenever it fits on one.
    case atomic(AnyView)
    /// A line item: drawn as its segments stacked, but a page break may fall
    /// between any two segments (never inside one).
    case splittable(PDFSplittableBlock)
}

struct PDFSplittableBlock {
    /// Stacked top to bottom with no spacing, the segments draw the whole
    /// block. Each segment is one unbreakable band (e.g. one photo row).
    let segments: [AnyView]
    /// Drawn at the top of a page that continues this block, ahead of the
    /// next segment (the item's "ITEM 003-05 (cont.)" header).
    let continuationHeader: AnyView
    /// Drawn after the last segment that fits on a page when the block
    /// continues on the next one - closes the item's box at the page foot.
    let closer: AnyView
}

@MainActor
enum PDFExportService {
    static let log = Logger(subsystem: "com.faainc.FA-Tools", category: "pdf")

    /// US Letter in points, derived from the .docx spec's twips (20 twips = 1pt)
    /// so both exports come off the same paper.
    static let pageSize = CGSize(
        width: CGFloat(DocxLayout.pageWidth) / 20,
        height: CGFloat(DocxLayout.pageHeight) / 20
    )

    /// The template's own margins on every side. The letterhead drawn behind
    /// each page puts the logo in the top band (page 1) and the bottom band
    /// (every page), so the content box has to stay clear of both - exactly
    /// the room the .docx margins reserve.
    static let margins = UIEdgeInsets(
        top: CGFloat(DocxLayout.marginTop) / 20,
        left: CGFloat(DocxLayout.marginLeftRight) / 20,
        bottom: CGFloat(DocxLayout.marginBottom) / 20,
        right: CGFloat(DocxLayout.marginLeftRight) / 20
    )

    /// The same full-page letterhead rasters the .docx puts in its headers:
    /// page 1 carries the top logo and address footer, later pages the bottom
    /// logo. Loaded once; Quartz embeds a reused CGImage only once per file.
    private static let letterheadFirstPage = letterhead(named: "letterhead-page1")
    private static let letterheadLaterPages = letterhead(named: "letterhead-page2plus")

    private static func letterhead(named name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)?.cgImage
    }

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
    static func pdfData(blocks: [PDFBlock], rasterizationScale: CGFloat = 2) -> Data? {
        guard !blocks.isEmpty else { return nil }
        let contentSize = contentSize
        guard contentSize.width > 0, contentSize.height > 0 else { return nil }

        let buffer = NSMutableData()
        guard let consumer = CGDataConsumer(data: buffer) else { return nil }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let pdf = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }

        var pageIndex = 0
        for group in paginate(blocks: blocks, contentSize: contentSize, rasterizationScale: rasterizationScale) {
            draw(group: group, into: pdf, contentSize: contentSize, rasterizationScale: rasterizationScale, pageIndex: &pageIndex)
        }
        pdf.closePDF()

        let data = buffer as Data
        return data.isEmpty ? nil : data
    }

    /// Greedily packs blocks onto pages.
    ///
    /// - Atomic blocks are never split: one that doesn't fit the rest of the
    ///   page starts the next page.
    /// - A splittable block (line item) goes on whole if it fits the rest of
    ///   the page. Otherwise its segments are placed one by one; when the next
    ///   segment doesn't fit, the page is closed with the block's `closer`
    ///   (if any of its segments are already on it) and the next page opens
    ///   with its `continuationHeader`. Room for the closer is reserved
    ///   whenever a non-final segment is placed, so the closer always fits.
    ///   If nothing of the block is on the page yet it simply starts the next
    ///   page - no "(cont.)" for an item that hasn't begun.
    /// - Anything (atomic block, or a single segment) taller than a full page
    ///   gets a group to itself and is sliced by `draw(group:...)` - the only
    ///   case where a break can land mid-content.
    private static func paginate(
        blocks: [PDFBlock],
        contentSize: CGSize,
        rasterizationScale: CGFloat
    ) -> [[AnyView]] {
        let pageHeight = contentSize.height
        var groups: [[AnyView]] = []
        var current: [AnyView] = []
        var used: CGFloat = 0

        func measure(_ view: AnyView) -> CGFloat {
            measuredHeight(of: view, width: contentSize.width, rasterizationScale: rasterizationScale)
        }
        func flush() {
            if !current.isEmpty { groups.append(current) }
            current = []
            used = 0
        }
        func fits(_ height: CGFloat) -> Bool {
            used + height <= pageHeight
        }

        for block in blocks {
            switch block {
            case .atomic(let view):
                let height = measure(view)
                if height > pageHeight {
                    flush()
                    groups.append([view])
                    continue
                }
                if !current.isEmpty, !fits(height) { flush() }
                current.append(view)
                used += height

            case .splittable(let item):
                let heights = item.segments.map(measure)
                let total = heights.reduce(0, +)
                if fits(total) {
                    current.append(contentsOf: item.segments)
                    used += total
                    continue
                }

                let headerHeight = measure(item.continuationHeader)
                let closerHeight = measure(item.closer)
                let lastIndex = item.segments.count - 1
                // Whether a segment of this block is on the page being filled.
                var segmentOnPage = false

                for (index, segment) in item.segments.enumerated() {
                    let height = heights[index]
                    let reserve = index < lastIndex ? closerHeight : 0
                    if fits(height + reserve) {
                        current.append(segment)
                        used += height
                        segmentOnPage = true
                        continue
                    }

                    // Page break inside (or just ahead of) this block.
                    if segmentOnPage {
                        // Always fits after a reserved placement; the check
                        // only matters after the fresh-page case below.
                        if fits(closerHeight) { current.append(item.closer) }
                        flush()
                        current = [item.continuationHeader]
                        used = headerHeight
                        segmentOnPage = false
                    } else if index == 0 {
                        flush()
                    }
                    // else: the page already opens with this block's
                    // continuation header (after an oversized segment below).

                    // On a fresh page the closer reservation is waived: a
                    // segment that fits the page is better unsliced with an
                    // open box bottom than sliced to make room for a line.
                    if fits(height) {
                        current.append(segment)
                        used += height
                        segmentOnPage = true
                    } else if height <= pageHeight {
                        // Fits a page, just not under the "(cont.)" header:
                        // an unsliced photo row beats a repeated header.
                        current = [segment]
                        used = height
                        segmentOnPage = true
                    } else {
                        // Taller than a page on its own: slice it, along with
                        // whatever already opens its page, and carry on under
                        // a fresh continuation header if the block goes on.
                        current.append(segment)
                        if index < lastIndex {
                            current.append(item.closer)
                            groups.append(current)
                            current = [item.continuationHeader]
                            used = headerHeight
                        } else {
                            groups.append(current)
                            current = []
                            used = 0
                        }
                        segmentOnPage = false
                    }
                }
            }
        }
        flush()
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
        rasterizationScale: CGFloat,
        pageIndex: inout Int
    ) {
        let page = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(group.enumerated()), id: \.offset) { $0.element }
        }
        let renderer = ImageRenderer(content: page)
        renderer.proposedSize = ProposedViewSize(width: contentSize.width, height: nil)

        // Copied out and back: an inout parameter can't be captured by the render closure.
        var nextPage = pageIndex
        defer { pageIndex = nextPage }
        renderer.render(rasterizationScale: rasterizationScale) { renderedSize, drawContent in
            guard renderedSize.height.isFinite, renderedSize.height > 0 else { return }
            let boxBottom = pageSize.height - margins.top - contentSize.height
            let printableBox = CGRect(
                x: margins.left,
                y: boxBottom,
                width: contentSize.width,
                height: contentSize.height
            )
            // The half-point slack absorbs rounding between the per-block
            // heights the paginator summed and this one combined layout, so a
            // page packed exactly full doesn't spill a blank second slice.
            let sliceCount = max(1, Int(ceil((renderedSize.height - 0.5) / contentSize.height)))

            for slice in 0..<sliceCount {
                pdf.beginPDFPage(nil)
                // PDF pages are transparent by default; the preview is a white
                // sheet, so paint one.
                pdf.setFillColor(UIColor.white.cgColor)
                pdf.fill(CGRect(origin: .zero, size: pageSize))
                // Letterhead behind the content, full bleed, as in the .docx.
                if let letterhead = nextPage == 0 ? letterheadFirstPage : letterheadLaterPages {
                    pdf.draw(letterhead, in: CGRect(origin: .zero, size: pageSize))
                }
                nextPage += 1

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

        // Fetched concurrently, through PhotoImageLoader's disk cache. The old
        // loop downloaded every photo one after another and downsampled each
        // on the main actor, which put a ~30-photo report at minutes before the
        // preview could draw; the cache also makes every later preview/export
        // of the same report local-only.
        let photos = report.sortedItems.flatMap(\.photos)
        await withTaskGroup(of: (UUID, UIImage?).self) { group in
            var next = 0
            func addNext() {
                guard next < photos.count else { return }
                let photo = photos[next]
                next += 1
                group.addTask { @MainActor in
                    (photo.id, await PhotoImageLoader.exportImage(for: photo))
                }
            }
            // A handful in flight at once: enough to hide latency without
            // flooding Storage or memory.
            for _ in 0..<6 { addNext() }
            for await (id, image) in group {
                if let image { images.photos[id] = image }
                addNext()
            }
        }

        return images
    }
}
