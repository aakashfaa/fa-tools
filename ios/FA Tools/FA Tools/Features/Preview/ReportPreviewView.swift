//
//  ReportPreviewView.swift
//  FA Tools
//
//  Mobile-adapted approximation of the branded template for on-device review
//  before export. The pixel-exact deliverable is the generated .docx
//  (DocxTemplateBuilder) - this screen just needs to evoke the same
//  structure/branding so the user can sanity-check content before sending.
//
//  This screen's content is also the source of the PDF export: `previewBlocks`
//  is the single description of the document, consumed both by the ScrollView
//  below and by PDFExportService, so the on-screen preview and the .pdf can't
//  drift apart. See PDFExportService for why the blocks are split up the way
//  they are (page packing) and why images have to be resolved first.
//

import SwiftUI

struct ReportPreviewView: View {
    let report: FieldReport

    @Environment(\.dismiss) private var dismiss
    /// Non-nil while an export is running; also identifies which button shows the
    /// spinner. Both formats share this one loading/error state.
    @State private var exportingFormat: ExportFormat?
    @State private var exportedFileURL: URL?
    @State private var showingShareSheet = false
    @State private var exportError: String?

    private var isExporting: Bool { exportingFormat != nil }

    private enum ExportFormat {
        case wordDoc
        case pdf
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(previewBlocks(images: .unresolved)) { $0.content }
                }
                .padding(.bottom, 24)
            }
            .background(Color.white)
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                // Both formats are first-class, so both are on screen: one tap
                // exports, with no format picker in between.
                VStack(spacing: 8) {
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

    /// The document, as the ordered atomic blocks both surfaces draw. Neither
    /// branch below is aware of *which* surface is rendering: the ScrollView
    /// concatenates the blocks, PDFExportService packs them onto pages. Anything
    /// added here therefore shows up in both places by construction.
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

        // The divider that opens the item list rides along with the first item, so
        // a page break can't strand a bare orange bar at the foot of a page.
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
        for (index, item) in items.enumerated() {
            if report.includeFloorReferences {
                if let headingText = levelHeadingText(
                    for: item.levelName,
                    previousLevelName: previousLevelName,
                    hasEmittedLevelHeading: hasEmittedLevelHeading
                ) {
                    blocks.append(PreviewBlock(id: "level-\(item.id)") { levelHeadingBar(headingText) })
                    if item.levelName != nil { hasEmittedLevelHeading = true }
                }
                previousLevelName = item.levelName
            }
            blocks.append(PreviewBlock(id: "item-\(item.id)") {
                VStack(alignment: .leading, spacing: 0) {
                    if index == 0 { divider }
                    LineItemPreviewBlock(
                        item: item,
                        reportDisplayNumber: report.displayNumber,
                        images: images
                    )
                }
            })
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

    /// Renders this screen's own blocks into a paginated Letter-size PDF. The
    /// rasters are resolved first because the render pass is synchronous - see
    /// PDFExportService.
    private func pdfFile() async throws -> URL {
        let images = await PDFExportService.resolveImages(for: report)
        let blocks = previewBlocks(images: images).map(\.content)
        guard let data = PDFExportService.pdfData(blocks: blocks) else {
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

/// One indivisible piece of the preview: drawn inline on screen, and kept whole on
/// a single PDF page whenever it fits on one.
private struct PreviewBlock: Identifiable {
    let id: String
    let content: AnyView

    init<Content: View>(id: String, @ViewBuilder content: () -> Content) {
        self.id = id
        self.content = AnyView(content())
    }
}

/// Splits a line-item row into its location column and its description column.
///
/// The location column takes `locationFraction` of the row's content width and
/// the description column the rest; with a single subview (the collapsed,
/// no-location case) that subview gets the whole width. The proportions - and
/// therefore the width the description photo is drawn at - are the same ones
/// DocxLayout.itemGridColumns encodes for the .docx, so the two surfaces print
/// the same row. A plain HStack can't express this: `.frame(width:)` would need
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
        // which is how the row grows to fit a description photo drawn at 80%
        // (or 100%) of the row instead of boxing it into a fixed height.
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

private struct LineItemPreviewBlock: View {
    let item: FieldReportItem
    let reportDisplayNumber: String
    let images: ReportPreviewImages

    /// Exactly the gate DocxBodyBuilder.itemBlock uses - one shared property, so
    /// this screen and the .docx can't disagree about whether an item keeps its
    /// location column or collapses to full-width description.
    private var showsLocationColumn: Bool { item.showsLocationColumn }

    /// Blank means blank - an unfilled note prints as an empty cell, never a
    /// placeholder dash. Same trimming and same rule as DocxBodyBuilder.itemBlock.
    private var locationText: String {
        item.locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var descriptionText: String {
        item.itemDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("ITEM")
                    .font(FAFont.arial(11, bold: true))
                    .foregroundStyle(.white)
                    .padding(8)
                    .frame(width: 70)
                    .background(FAColor.accentOrange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayNumber(reportDisplayNumber: reportDisplayNumber))
                        .font(FAFont.arial(13, bold: true))
                    if !item.title.isEmpty {
                        Text(item.title).font(FAFont.arial(13, bold: true))
                    }
                }
                .foregroundStyle(FAColor.navy)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FAColor.lightGrayFill)
            }

            // A row with neither note filled in isn't printed at all, rather
            // than leaving an empty band under the item header.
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

            ItemRowLayout(spacing: 8) {
                if showsLocationColumn {
                    photoGrid(for: .location)
                }
                photoGrid(for: .description)
            }
            .padding(8)
            .background(FAColor.nearWhiteFill)
        }
        .overlay(RoundedRectangle(cornerRadius: 0).stroke(FAColor.borderGray, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Two equal columns, deliberately *not* a LazyVGrid: a lazy container only
    /// materialises what a viewport asks for, and ImageRenderer's off-screen pass
    /// (the PDF export) has no viewport. Photo counts per slot are small enough
    /// that laziness bought nothing here anyway.
    private func photoGrid(for slot: PhotoSlot) -> some View {
        let photos = item.photos(in: slot)
        let rows = stride(from: 0, to: photos.count, by: 2).map { start in
            Array(photos[start..<min(start + 2, photos.count)])
        }
        return VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 4) {
                    ForEach(row) { photo in
                        PreviewThumbnail(photo: photo, preloaded: images.photos[photo.id])
                            .frame(maxWidth: .infinity)
                    }
                    // A lone photo (the only one in the slot, or an odd one out
                    // trailing a full row) fills the whole row instead of being
                    // squeezed to column width - matches the same fix in the
                    // .docx's photoCellParagraph, which no longer halves a
                    // single image's width either.
                }
            }
        }
        .frame(minHeight: photos.isEmpty ? 60 : nil)
        .overlay {
            if photos.isEmpty {
                Text(slot == .location ? "Insert site photo" : "Insert site photo / detail photo")
                    .font(FAFont.arial(9))
                    .foregroundStyle(FAColor.midGray)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

private struct PreviewThumbnail: View {
    let photo: FieldReportItemPhoto
    /// Supplied by the PDF pass, whose renderer never runs the `.task` below.
    let preloaded: UIImage?

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image = preloaded ?? image {
                // Fit, not fill - same reason as PhotoSlotStrip's thumbnails,
                // and doubly so here: this screen exists to preview what the
                // .docx will contain, and the .docx never crops (every photo is
                // sized by its own aspect ratio in DocxImage.inlineDrawing).
                //
                // Deliberately unconstrained in height: the photo takes the full
                // width its column offers and the row grows to the height that
                // implies, exactly as the .docx's inline drawing does. A fixed
                // height here was what left the description photo printing small
                // in the middle of an over-wide, half-empty row.
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                // Nothing to size from yet - hold a modest placeholder band open
                // until the file loads (or, if it never does, print one).
                Rectangle().fill(FAColor.lightGrayFill).frame(height: 60)
            }
        }
        .frame(maxWidth: .infinity)
        .background(FAColor.lightGrayFill)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .task {
            guard preloaded == nil, let fileName = photo.localFileName else { return }
            image = UIImage(contentsOfFile: PhotoStorageService.url(for: fileName).path)
        }
    }
}
