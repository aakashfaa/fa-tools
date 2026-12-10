//
//  ReportPreviewView.swift
//  FA Tools
//
//  Report preview. The screen displays the *actual generated PDF* (PDFKit),
//  so what the user reviews is exactly what "Export as PDF" produces - same
//  blocks, same page packing, same resolved images.
//
//  `previewBlocks` is the single description of the document. Its SwiftUI
//  views are never drawn on screen directly: they are the PDF renderer's
//  input, consumed by PDFExportService (ImageRenderer onto US-Letter pages,
//  with margins, pagination and "(cont.)" headers). The Word export is a
//  separate builder (DocxTemplateBuilder) with an equivalent layout.
//
//  Images are resolved once per screen appearance and reused; changing the
//  photo size only re-runs layout. Overlapping generations are guarded so the
//  latest one wins, and the previous document stays visible meanwhile.
//
//  Item photos are laid out by ReportPhotoLayout (fixed height per report
//  photo size, packed into rows) - the same packing DocxTemplateBuilder uses.
//

import OSLog
import PDFKit
import SwiftData
import SwiftUI

struct ReportPreviewView: View {
    let report: FieldReport

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    /// Non-nil while an export is running; also identifies which button shows the
    /// spinner. Both formats share this one loading/error state.
    @State private var exportingFormat: ExportFormat?
    @State private var exportedFileURL: URL?
    @State private var showingShareSheet = false
    @State private var exportError: String?

    // PDF preview state.
    @State private var document: PDFDocument?
    /// Bytes behind `document`, and the photo size they were laid out for, so
    /// "Export as PDF" can reuse them instead of rendering again.
    @State private var documentData: Data?
    @State private var documentSize: ReportPhotoSize?
    @State private var isGenerating = false
    @State private var renderError: String?
    @State private var generationID = 0
    /// Rasters don't depend on photo size: resolved once per appearance.
    @State private var imagesTask: Task<ReportPreviewImages, Never>?

    private var isExporting: Bool { exportingFormat != nil }

    private enum ExportFormat {
        case wordDoc
        case pdf
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(white: 0.85)
                if let document {
                    PDFDocumentView(document: document)
                }
                if document == nil, let renderError, !isGenerating {
                    VStack(spacing: 12) {
                        Text(renderError)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                            .multilineTextAlignment(.center)
                        Button("Retry") { Task { await generatePreview() } }
                            .buttonStyle(FASecondaryButtonStyle())
                    }
                    .padding()
                } else if isGenerating {
                    ProgressView()
                        .padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .ignoresSafeArea(edges: .horizontal)
            .task(id: report.photoSize) { await generatePreview() }
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .top) {
                // Pinned under the nav bar rather than buried in the scroll
                // content: it's the one layout knob, and the preview below
                // regenerates the PDF as it changes.
                HStack(spacing: 12) {
                    Text("Photo size")
                        .font(FATextStyle.label)
                        .foregroundStyle(FAColor.navy)
                    Picker("Photo size", selection: photoSizeBinding) {
                        ForEach(ReportPhotoSize.allCases) { size in
                            Text(size.label).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
            }
            .safeAreaInset(edge: .bottom) {
                // Both formats are first-class, so both are on screen: one tap
                // exports, with no format picker in between.
                VStack(spacing: 8) {
                    if document != nil, let renderError {
                        Text(renderError)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                    }
                    if let exportError {
                        Text(exportError)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                    }
                    Button {
                        Task { await export(.wordDoc) }
                    } label: {
                        if exportingFormat == .wordDoc {
                            ProgressView().tint(.white)
                        } else {
                            Label("Export as Word Doc", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(FAPrimaryButtonStyle())
                    .disabled(isExporting)

                    Button {
                        Task { await export(.pdf) }
                    } label: {
                        if exportingFormat == .pdf {
                            ProgressView()
                        } else {
                            Label("Export as PDF", systemImage: "doc.richtext")
                        }
                    }
                    .buttonStyle(FASecondaryButtonStyle())
                    .disabled(isExporting)
                }
                .padding()
                .background(.ultraThinMaterial)
            }
            .sheet(isPresented: $showingShareSheet) {
                if let exportedFileURL {
                    ShareSheet(activityItems: [exportedFileURL])
                }
            }
        }
    }

    /// The photo size is a per-report setting that syncs like any other edit,
    /// so changing it marks the report dirty and nudges a sync.
    private var photoSizeBinding: Binding<ReportPhotoSize> {
        Binding(
            get: { report.photoSize },
            set: { newValue in
                guard newValue != report.photoSize else { return }
                report.photoSize = newValue
                report.updatedAt = .now
                if report.syncStatus == .synced { report.syncStatus = .pending }
                try? modelContext.save()
                SyncService.shared.triggerSync()
            }
        )
    }

    /// The document, as the ordered blocks PDFExportService packs onto pages.
    private func previewBlocks(images: ReportPreviewImages) -> [PreviewBlock] {
        var blocks: [PreviewBlock] = []

        // The title band and metadata grid always print together.
        blocks.append(PreviewBlock(id: "header") {
            VStack(alignment: .leading, spacing: 0) {
                header
                divider
                metadataGrid
            }
        })

        // Identical condition to DocxBodyBuilder's general-notes block: the
        // per-report include switch suppresses the section on both surfaces
        // without touching the text.
        if report.includeGeneralNotes, let notes = report.generalNotes, !notes.isEmpty {
            blocks.append(PreviewBlock(id: "generalNotes") { generalNotesSection(notes) })
        }

        // The divider that opens the item list - and any level heading - rides
        // along inside its item's first segment, so a page break can't strand
        // a bare orange bar or a heading at the foot of a page.
        let items = report.sortedItems
        if items.isEmpty {
            blocks.append(PreviewBlock(id: "itemsDivider") { divider })
        }
        // Tracks the previous item's `levelName` so a heading bar is inserted
        // only where the level actually changes, without reordering anything.
        // Double-optional so "no item processed yet" is distinguishable from
        // "the previous item's level was nil". An item with a nil `levelName`
        // (no floor assigned) gets its own "UNASSIGNED" heading only when it
        // follows a real level - closing that level's section instead of
        // letting the item silently inherit it - and only once some real
        // level heading has already printed, so a project that never uses
        // levels stays bar-free.
        var previousLevelName: String?? = nil
        var hasEmittedLevelHeading = false
        let photoSize = report.photoSize
        for (index, item) in items.enumerated() {
            var headingText: String?
            if report.includeFloorReferences {
                headingText = levelHeadingText(
                    for: item.levelName,
                    previousLevelName: previousLevelName,
                    hasEmittedLevelHeading: hasEmittedLevelHeading
                )
                if headingText != nil, item.levelName != nil { hasEmittedLevelHeading = true }
                previousLevelName = item.levelName
            }
            let showsDivider = index == 0
            let leading: AnyView? = (showsDivider || headingText != nil)
                ? AnyView(VStack(spacing: 0) {
                    if showsDivider { divider }
                    if let headingText { levelHeadingBar(headingText) }
                })
                : nil
            let parts = LineItemPreviewParts(
                item: item,
                reportDisplayNumber: report.displayNumber,
                images: images,
                photoSize: photoSize
            )
            blocks.append(PreviewBlock(
                id: "item-\(item.id)",
                pdfBlock: .splittable(PDFSplittableBlock(
                    segments: parts.segments(leading: leading),
                    continuationHeader: parts.continuationHeader,
                    closer: parts.closer
                ))
            ))
        }

        if !report.openAndReferencedItems.isEmpty {
            blocks.append(PreviewBlock(id: "openItems") {
                VStack(alignment: .leading, spacing: 0) {
                    divider
                    openItemsSection
                }
            })
        }

        return blocks
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("FIELD REPORT")
                .font(FAFont.montserrat(26, .extrabold))
                .foregroundStyle(FAColor.navy)
            Text("Construction Observation Report")
                .font(FAFont.montserrat(13, .regular))
                .foregroundStyle(FAColor.midGray)
            Text(report.displayNumber)
                .font(FAFont.arial(22, bold: true))
                .foregroundStyle(FAColor.accentOrange)
                .padding(.top, 4)
        }
        .padding(16)
    }

    private var divider: some View {
        Rectangle().fill(FAColor.accentOrange).frame(height: 8)
    }

    private var metadataGrid: some View {
        VStack(spacing: 0) {
            metadataRow("CLIENT", report.project?.clientName ?? "\u{2014}", "PROJECT NO.", report.project?.number ?? "\u{2014}")
            metadataRow("PROJECT", report.project?.name ?? "\u{2014}", "REPORT BY", report.reporterName)
            metadataRow("REPORT NO.", report.displayNumber, "DATE", report.reportDate.formatted(date: .abbreviated, time: .omitted))
            metadataRow("TIME", report.startTime.formatted(date: .omitted, time: .shortened), "WEATHER", report.weatherSummary ?? "\u{2014}")
            if let copies = report.copies, !copies.isEmpty {
                metadataFullRow("COPIES", copies)
            }
        }
        .background(FAColor.white)
    }

    private func metadataRow(_ label1: String, _ value1: String, _ label2: String, _ value2: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                metadataCell(label1, value1)
                metadataCell(label2, value2)
            }
            Divider()
        }
    }

    private func metadataCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(FAFont.montserrat(10, .semibold)).foregroundStyle(FAColor.midGray)
            Text(value).font(FAFont.montserrat(13, .regular)).foregroundStyle(FAColor.navy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metadataFullRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(FAFont.montserrat(10, .semibold)).foregroundStyle(FAColor.midGray)
            Text(value).font(FAFont.montserrat(13, .regular)).foregroundStyle(FAColor.navy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func generalNotesSection(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("GENERAL NOTES")
                .font(FAFont.arial(11, bold: true))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(FAColor.navy)
            Text(notes)
                .font(FAFont.arial(13))
                .foregroundStyle(FAColor.navy)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A floor/level heading bar, styled identically to the GENERAL NOTES bar
    /// (navy background, white bold Arial 11), inserted ahead of the first item
    /// of each level whenever `report.includeFloorReferences` is on. Also used
    /// for the synthetic "UNASSIGNED" heading - see `levelHeadingText`.
    private func levelHeadingBar(_ levelName: String) -> some View {
        Text(levelName.uppercased())
            .font(FAFont.arial(11, bold: true))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(FAColor.navy)
    }

    /// Decides what heading text, if any, should precede an item with this
    /// `levelName`, given the previous item's level and whether a real level
    /// heading has already printed in this report. Identical logic to
    /// DocxBodyBuilder's copy: transitioning into a real level always
    /// headings; transitioning from a real level into "no floor" closes that
    /// section with an "UNASSIGNED" heading, but only once some real level
    /// has already opened one.
    private func levelHeadingText(for levelName: String?, previousLevelName: String??, hasEmittedLevelHeading: Bool) -> String? {
        guard previousLevelName == nil || previousLevelName! != levelName else { return nil }
        if let levelName { return levelName }
        return hasEmittedLevelHeading ? "UNASSIGNED" : nil
    }

    /// One unified table for both row sources - items still flagged open on a
    /// prior report, and items explicitly cited into this report via
    /// `itemReferences` (see FieldReport.openAndReferencedItems, which the docx
    /// builder renders from too). Every row is numbered against its **own**
    /// report, so an imported 003-05 still reads 003-05 here.
    private var openItemsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(report.openAndReferencedItemsHeading)
                .font(FAFont.montserrat(15, .bold))
                .foregroundStyle(FAColor.navy)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            VStack(spacing: 0) {
                HStack {
                    Text("Item").font(FAFont.arial(11, bold: true)).foregroundStyle(.white)
                    Spacer()
                }
                .padding(8)
                .background(FAColor.navy)

                ForEach(report.openAndReferencedItems) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.displayNumber(reportDisplayNumber: originReportDisplayNumber(for: item)))
                            Text(item.createdAt.formatted(date: .numeric, time: .omitted))
                        }
                        .font(FAFont.arial(11))
                        .foregroundStyle(FAColor.midGray)
                        .frame(width: 90, alignment: .leading)

                        Text(item.itemDescription ?? item.title)
                            .font(FAFont.arial(12))
                            .foregroundStyle(FAColor.navy)
                    }
                    .padding(10)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func originReportDisplayNumber(for item: FieldReportItem) -> String {
        item.report?.displayNumber ?? "\u{2014}"
    }

    /// One loading/error path for both formats - only the file-producing step
    /// differs - so the share sheet is presented identically either way.
    private func export(_ format: ExportFormat) async {
        exportingFormat = format
        exportError = nil
        defer { exportingFormat = nil }
        do {
            switch format {
            case .wordDoc: exportedFileURL = try await wordDocFile()
            case .pdf: exportedFileURL = try await pdfFile()
            }
            showingShareSheet = true
        } catch {
            exportError = "Couldn't generate the report: \(error.localizedDescription)"
        }
    }

    private func wordDocFile() async throws -> URL {
        let data = try await DocxTemplateBuilder.build(report: report)
        return try writeToTemporaryFile(data, pathExtension: "docx")
    }

    /// Resolved rasters, shared by every generation of this appearance.
    private func resolvedImages() async -> ReportPreviewImages {
        if let imagesTask { return await imagesTask.value }
        let task = Task { await PDFExportService.resolveImages(for: report) }
        imagesTask = task
        return await task.value
    }

    /// Lays the blocks out into PDF data for the current photo size (the same
    /// call chain the export uses). Main-actor, synchronous render.
    private func renderPDF() async -> Data? {
        let resolveStart = Date()
        let images = await resolvedImages()
        await Task.yield()
        let renderStart = Date()
        let blocks = previewBlocks(images: images).map(\.pdfBlock)
        let data = PDFExportService.pdfData(blocks: blocks)
        PDFExportService.log.info("preview: images \(renderStart.timeIntervalSince(resolveStart), format: .fixed(precision: 2))s, render \(Date().timeIntervalSince(renderStart), format: .fixed(precision: 2))s, \(images.photos.count) photos, \(data?.count ?? 0) bytes")
        return data
    }

    /// (Re)generates the on-screen PDF. The old document stays up until the
    /// new one is ready; if a newer generation starts meanwhile, this one's
    /// result is dropped.
    private func generatePreview() async {
        generationID += 1
        let id = generationID
        isGenerating = true
        renderError = nil
        await Task.yield()
        let size = report.photoSize
        let data = await renderPDF()
        guard id == generationID else { return }
        isGenerating = false
        if let data, let doc = PDFDocument(data: data) {
            documentData = data
            documentSize = size
            document = doc
        } else {
            renderError = "Couldn't render the preview: the pages couldn't be rendered."
        }
    }

    /// Reuses the preview's bytes when they match the current photo size.
    private func pdfFile() async throws -> URL {
        let data: Data
        if let documentData, documentSize == report.photoSize {
            data = documentData
        } else if let fresh = await renderPDF() {
            data = fresh
        } else {
            throw ExportError.pdfRenderFailed
        }
        return try writeToTemporaryFile(data, pathExtension: "pdf")
    }

    private func writeToTemporaryFile(_ data: Data, pathExtension: String) throws -> URL {
        let fileName = "Field Report \(report.displayNumber).\(pathExtension)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    private enum ExportError: LocalizedError {
        case pdfRenderFailed

        var errorDescription: String? {
            switch self {
            case .pdfRenderFailed: return "the pages couldn't be rendered"
            }
        }
    }
}

/// One piece of the document, handed to PDFExportService for page packing
/// (atomic, or - for a line item - splittable between its photo rows).
private struct PreviewBlock: Identifiable {
    let id: String
    let pdfBlock: PDFBlock

    init<Content: View>(id: String, @ViewBuilder content: () -> Content) {
        self.id = id
        self.pdfBlock = .atomic(AnyView(content()))
    }

    init(id: String, pdfBlock: PDFBlock) {
        self.id = id
        self.pdfBlock = pdfBlock
    }
}

/// PDFKit viewer: continuous vertical scroll, white pages with visible gaps
/// on a gray background.
private struct PDFDocumentView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        view.backgroundColor = UIColor(white: 0.85, alpha: 1)
        view.pageShadowsEnabled = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        guard view.document !== document else { return }
        // Keep the reading position across a regeneration.
        var restore: (Int, CGPoint)?
        if let old = view.document, let page = view.currentPage, let dest = view.currentDestination {
            restore = (old.index(for: page), dest.point)
        }
        view.document = document
        if let (index, point) = restore, let page = document.page(at: min(index, document.pageCount - 1)) {
            view.go(to: PDFDestination(page: page, at: point))
        }
    }
}

/// Splits a line-item row into its location column and its description column.
///
/// The location column takes `locationFraction` of the row's content width and
/// the description column the rest; with a single subview (the collapsed,
/// no-location case) that subview gets the whole width. The proportions - and
/// therefore the width the description photo rows are packed into - are the
/// same ones DocxLayout.itemGridColumns encodes for the .docx, so the two
/// surfaces print the same row. A plain HStack can't express this: `.frame(width:)` would need
/// a container width nothing here knows, and flexible frames only ever split
/// evenly.
private struct ItemRowLayout: Layout {
    /// 20%, mirroring DocxLayout.itemLocationColumnWidth over the item table's
    /// total width.
    static let locationFraction: CGFloat = 0.2

    var spacing: CGFloat = 0

    /// Column widths for `count` subviews across `total` points.
    private func columnWidths(total: CGFloat, count: Int) -> [CGFloat] {
        let total = max(total, 0)
        guard count > 1 else { return Array(repeating: total, count: max(count, 0)) }
        let content = max(total - spacing, 0)
        let location = (content * Self.locationFraction).rounded()
        return [location, content - location]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.replacingUnspecifiedDimensions().width
        let widths = columnWidths(total: total, count: subviews.count)
        // Row height is whatever the tallest column needs at its own width -
        // the location photo stack or the description photo row, whose
        // heights both follow from their column widths (see PhotoRowLayout).
        let height = zip(subviews, widths)
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = columnWidths(total: bounds.width, count: subviews.count)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: nil)
            )
            x += width + spacing
        }
    }
}

/// One line item's printable pieces, built for PDFExportService's splittable
/// block: the item is a list of segments - segment 0 is everything down to
/// (and including) the first description photo row, each later segment is
/// one more photo row - so a page break can only ever fall *between* photo
/// rows, never through a photo. Stacked with no spacing, the segments draw
/// the exact same bordered box an unsplit item does; that stacked form is
/// also what the on-screen preview shows.
private struct LineItemPreviewParts {
    let item: FieldReportItem
    let reportDisplayNumber: String
    let images: ReportPreviewImages
    let photoSize: ReportPhotoSize

    /// Outer inset of the item box on the page, and the photo band's inner
    /// padding. The vertical seam between stacked photo rows is `rowSeam`;
    /// a continuation header and a closer each carry a strip of band so the
    /// band still has its full padding where a page break cuts it.
    private static let horizontalInset: CGFloat = 16
    private static let verticalInset: CGFloat = 10
    private static let bandPadding: CGFloat = 8
    private static let rowSeam: CGFloat = 4

    /// Exactly the gate DocxBodyBuilder.itemBlock uses - one shared property, so
    /// this screen and the .docx can't disagree about whether an item keeps its
    /// location column or collapses to full-width description.
    private var showsLocationColumn: Bool { item.showsLocationColumn }

    private var columnFraction: CGFloat {
        ReportPhotoLayout.columnFraction(showsLocationColumn: showsLocationColumn)
    }

    /// Blank means blank - an unfilled note prints as an empty cell, never a
    /// placeholder dash. Same trimming and same rule as DocxBodyBuilder.itemBlock.
    private var locationText: String {
        item.locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var descriptionText: String {
        item.itemDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var displayNumber: String {
        item.displayNumber(reportDisplayNumber: reportDisplayNumber)
    }

    /// Width/height a photo is laid out at. The PDF pass uses the resolved
    /// raster itself (the same downsampled bytes the .docx embeds, so both
    /// exports pack identical rows); a photo whose raster couldn't be resolved
    /// falls back to its file header.
    private func aspectRatio(of photo: FieldReportItemPhoto) -> CGFloat {
        if let image = images.photos[photo.id], image.size.width > 0, image.size.height > 0 {
            return ReportPhotoLayout.sanitized(image.size.width / image.size.height)
        }
        if let fileName = photo.localFileName,
           let aspect = ReportPhotoLayout.aspectRatio(ofLocalFile: fileName) {
            return ReportPhotoLayout.sanitized(aspect)
        }
        return ReportPhotoLayout.defaultAspectRatio
    }

    // MARK: - Segments

    /// - Parameter leading: printed above the item box inside segment 0 (the
    ///   orange divider opening the item list and/or a level heading bar), so
    ///   it can never be stranded at a page foot apart from its item.
    func segments(leading: AnyView?) -> [AnyView] {
        let photos = item.photos(in: .description)
        let aspects = photos.map(aspectRatio(of:))
        let rows = ReportPhotoLayout.rows(aspectRatios: aspects, size: photoSize, columnFraction: columnFraction)
        let rowCount = max(rows.count, 1)

        return (0..<rowCount).map { rowIndex in
            let isFirst = rowIndex == 0
            let isLast = rowIndex == rowCount - 1
            return AnyView(
                VStack(alignment: .leading, spacing: 0) {
                    if isFirst, let leading { leading }
                    VStack(alignment: .leading, spacing: 0) {
                        if isFirst {
                            headerRow(lines: item.title.isEmpty ? [displayNumber] : [displayNumber, item.title])
                            textRow
                        }
                        photoBand(rowIndex: rowIndex, isLast: isLast, rows: rows, photos: photos, aspects: aspects)
                    }
                    .modifier(ItemBoxEdges(top: isFirst, bottom: isLast))
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.top, isFirst ? Self.verticalInset : 0)
                    .padding(.bottom, isLast ? Self.verticalInset : 0)
                }
            )
        }
    }

    /// Opens a page that continues this item: the same ITEM header, marked
    /// "(cont.)", over a strip of photo band that tops up the next row's seam
    /// to the band's full padding.
    var continuationHeader: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 0) {
                headerRow(lines: ["\(displayNumber) (cont.)"])
                FAColor.nearWhiteFill.frame(height: Self.bandPadding - Self.rowSeam)
            }
            .modifier(ItemBoxEdges(top: true, bottom: false))
            .padding(.horizontal, Self.horizontalInset)
            .padding(.top, Self.verticalInset)
        )
    }

    /// Closes the item's box at the foot of a page it continues past: the
    /// band's bottom padding plus the bottom border.
    var closer: AnyView {
        AnyView(
            FAColor.nearWhiteFill
                .frame(height: Self.bandPadding)
                .modifier(ItemBoxEdges(top: false, bottom: true))
                .padding(.horizontal, Self.horizontalInset)
        )
    }

    // MARK: - Pieces

    private func headerRow(lines: [String]) -> some View {
        HStack(spacing: 0) {
            Text("ITEM")
                .font(FAFont.arial(11, bold: true))
                .foregroundStyle(.white)
                .padding(8)
                .frame(width: 70)
                .background(FAColor.accentOrange)
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(FAFont.arial(13, bold: true))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // .resolved too: resolving on a later visit mustn't strip the
                // tag from the report where the item was flagged.
                if item.status != nil {
                    followUpTag
                }
            }
            .foregroundStyle(FAColor.navy)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FAColor.lightGrayFill)
        }
    }

    /// Flagged for follow-up: the same small orange-outlined tag the .docx
    /// export puts at the right end of the item's title row.
    private var followUpTag: some View {
        Text("\u{2691} FOLLOW-UP")
            .font(FAFont.arial(9, bold: true))
            .kerning(0.5)
            .foregroundStyle(FAColor.accentOrange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(FAColor.accentOrange, lineWidth: 1.25))
            .fixedSize()
    }

    /// A row with neither note filled in isn't printed at all, rather than
    /// leaving an empty band under the item header.
    @ViewBuilder
    private var textRow: some View {
        if !locationText.isEmpty || !descriptionText.isEmpty {
            ItemRowLayout {
                if showsLocationColumn {
                    Text(locationText)
                        .font(FAFont.arial(10, bold: true))
                        .foregroundStyle(FAColor.midGray)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(descriptionText)
                    .font(FAFont.arial(12))
                    .foregroundStyle(FAColor.navy)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(Divider(), alignment: .bottom)
        }
    }

    /// One slice of the near-white photo band: the location photos (first row
    /// only; later rows hold an empty spacer there so the 20/80 split - and so
    /// the description photos' alignment - is unchanged) beside one packed
    /// row of description photos.
    private func photoBand(
        rowIndex: Int,
        isLast: Bool,
        rows: [[Int]],
        photos: [FieldReportItemPhoto],
        aspects: [CGFloat]
    ) -> some View {
        ItemRowLayout(spacing: 8) {
            if showsLocationColumn {
                if rowIndex == 0 {
                    locationStack
                } else {
                    Color.clear.frame(height: 0)
                }
            }
            descriptionRow(rowIndex: rowIndex, rows: rows, photos: photos, aspects: aspects)
        }
        .padding(.horizontal, Self.bandPadding)
        .padding(.top, rowIndex == 0 ? Self.bandPadding : Self.rowSeam)
        .padding(.bottom, isLast ? Self.bandPadding : 0)
        .background(FAColor.nearWhiteFill)
    }

    /// Photos at the report's fixed photo height, widths from their own
    /// aspect ratios, left-aligned - see ReportPhotoLayout. Deliberately plain
    /// Layouts rather than a LazyVGrid or GeometryReader: a lazy container only
    /// materialises what a viewport asks for, and ImageRenderer's off-screen
    /// pass (the PDF export) has no viewport.
    @ViewBuilder
    private func descriptionRow(
        rowIndex: Int,
        rows: [[Int]],
        photos: [FieldReportItemPhoto],
        aspects: [CGFloat]
    ) -> some View {
        if rows.indices.contains(rowIndex) {
            let indices = rows[rowIndex]
            let geometry = ReportPhotoLayout.rowGeometry(
                aspectRatios: indices.map { aspects[$0] },
                size: photoSize,
                columnFraction: columnFraction
            )
            PhotoRowLayout(
                widths: geometry.widths,
                height: geometry.height,
                columnFraction: columnFraction,
                gap: ReportPhotoLayout.gapFraction
            ) {
                ForEach(indices, id: \.self) { index in
                    PreviewThumbnail(photo: photos[index], preloaded: images.photos[photos[index].id])
                }
            }
        } else {
            emptySlot(.description)
        }
    }

    /// Location photos (the key-plan snippet) one per line at the full width
    /// of the 20% column: two side by side there would each be too small to
    /// read.
    @ViewBuilder
    private var locationStack: some View {
        let photos = item.photos(in: .location)
        if photos.isEmpty {
            emptySlot(.location)
        } else {
            VStack(spacing: Self.rowSeam) {
                ForEach(photos) { photo in
                    PhotoRowLayout(
                        widths: [1],
                        height: 1 / aspectRatio(of: photo),
                        columnFraction: 1,
                        gap: 0
                    ) {
                        PreviewThumbnail(photo: photo, preloaded: images.photos[photo.id])
                    }
                }
            }
        }
    }

    private func emptySlot(_ slot: PhotoSlot) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: 60)
            .overlay {
                Text(slot == .location ? "Insert site photo" : "Insert site photo / detail photo")
                    .font(FAFont.arial(9))
                    .foregroundStyle(FAColor.midGray)
                    .multilineTextAlignment(.center)
            }
    }
}

/// One row of photos sized as ReportPhotoLayout describes them: `widths`,
/// `height` and `gap` are fractions of U, the item's inner width, recovered
/// from the column width this layout is offered (U = column / columnFraction).
/// Sizing from the proposal - not a GeometryReader - is what lets the same
/// view measure correctly under ImageRenderer for the PDF.
private struct PhotoRowLayout: Layout {
    var widths: [CGFloat]
    var height: CGFloat
    var columnFraction: CGFloat
    var gap: CGFloat

    private func columnWidth(_ proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite, proposed > 0 else { return 300 }
        return proposed
    }

    private func unit(forColumnWidth width: CGFloat) -> CGFloat {
        columnFraction > 0 ? width / columnFraction : width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = columnWidth(proposal.width)
        return CGSize(width: width, height: height * unit(forColumnWidth: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let unit = unit(forColumnWidth: bounds.width)
        let rowHeight = height * unit
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = (widths.indices.contains(index) ? widths[index] : 0) * unit
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: rowHeight)
            )
            x += width + gap * unit
        }
    }
}

/// Draws the chosen edges of an item's border. Each stacked segment of an
/// item draws its left/right edges; only the first draws the top and only the
/// last the bottom, so the stack reads as one box - and a page break between
/// segments leaves no stray lines.
private struct ItemBoxEdges: ViewModifier {
    var top: Bool
    var bottom: Bool

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                HStack(spacing: 0) {
                    edge.frame(width: 1)
                    Spacer(minLength: 0)
                    edge.frame(width: 1)
                }
                VStack(spacing: 0) {
                    if top { edge.frame(height: 1) }
                    Spacer(minLength: 0)
                    if bottom { edge.frame(height: 1) }
                }
            }
        }
    }

    private var edge: some View {
        Rectangle().fill(FAColor.borderGray)
    }
}

private struct PreviewThumbnail: View {
    let photo: FieldReportItemPhoto
    /// Resolved by the PDF pass; ImageRenderer never runs `.task`, so there is
    /// no lazy loading here.
    let preloaded: UIImage?

    var body: some View {
        Group {
            if let image = preloaded {
                // Fit, not fill - the .docx never crops. The frame this is
                // offered (PhotoRowLayout) already has the photo's own aspect
                // ratio, so fitting fills it exactly.
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(FAColor.lightGrayFill)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FAColor.lightGrayFill)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
