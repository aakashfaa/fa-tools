//
//  DocxTemplateBuilder.swift
//  FA Tools
//
//  Builds a .docx byte-for-byte from report data, matching
//  FAA_Field_Report_Template.docx's fonts/colors/table structure exactly
//  (see DocxSpec.swift). Runs fully on-device so export/preview works with
//  zero connectivity, falling back to a Storage download only for the rare
//  case a photo's local file was already purged post-upload.
//
//  Requires the ZIPFoundation Swift Package to be added to the target - see
//  SETUP.md.
//

import Foundation
import UIKit
import Supabase
import ZIPFoundation

enum DocxTemplateBuilder {
    enum BuildError: Error {
        case archiveCreationFailed
    }

    static func build(report: FieldReport) async throws -> Data {
        let body = DocxBodyBuilder()
        let documentBodyXML = await body.build(report: report)
        let documentXML = XMLParts.document(bodyXML: documentBodyXML)
        let documentRelsXML = XMLParts.documentRels(imageEmbeds: body.images.embeds)

        let header2 = DocxHeaderBuilder(mediaPrefix: "header2-image")
        let header2XML = header2.buildFirstPageHeader()
        let header2RelsXML = XMLParts.headerRels(imageEmbeds: header2.images.embeds)

        let header1 = DocxHeaderBuilder(mediaPrefix: "header1-image")
        let header1XML = header1.buildDefaultHeader(report: report)
        let header1RelsXML = XMLParts.headerRels(imageEmbeds: header1.images.embeds)

        guard let archive = try? Archive(accessMode: .create) else {
            throw BuildError.archiveCreationFailed
        }

        try addXML(XMLParts.contentTypes, path: "[Content_Types].xml", to: archive)
        try addXML(XMLParts.rootRels, path: "_rels/.rels", to: archive)
        try addXML(XMLParts.docPropsCore, path: "docProps/core.xml", to: archive)
        try addXML(XMLParts.docPropsApp, path: "docProps/app.xml", to: archive)

        try addXML(documentXML, path: "word/document.xml", to: archive)
        try addXML(documentRelsXML, path: "word/_rels/document.xml.rels", to: archive)
        try addXML(header1XML, path: "word/header1.xml", to: archive)
        try addXML(header1RelsXML, path: "word/_rels/header1.xml.rels", to: archive)
        try addXML(header2XML, path: "word/header2.xml", to: archive)
        try addXML(header2RelsXML, path: "word/_rels/header2.xml.rels", to: archive)
        try addXML(XMLParts.styles, path: "word/styles.xml", to: archive)
        try addXML(XMLParts.settings, path: "word/settings.xml", to: archive)

        for embed in body.images.embeds + header1.images.embeds + header2.images.embeds {
            try addData(embed.data, path: "word/media/\(embed.mediaFileName)", to: archive)
        }

        return archive.data ?? Data()
    }

    private static func addXML(_ xml: String, path: String, to archive: Archive) throws {
        let data = Data(xml.utf8)
        try addData(data, path: path, to: archive)
    }

    private static func addData(_ data: Data, path: String, to archive: Archive) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            // ZIPFoundation 0.9.20 defaults this to .none, which stored the XML
            // parts (and, before the photo downsampling above, the photos too)
            // completely uncompressed.
            compressionMethod: .deflate,
            bufferSize: 65536,
            provider: { position, size in
                data.subdata(in: Data.Index(position)..<Int(position) + size)
            }
        )
    }
}

/// Fetches the freshest available bytes for a photo: local file if still
/// present (works offline), else falls back to Supabase Storage.
private func imageData(for photo: FieldReportItemPhoto) async -> Data? {
    if let fileName = photo.localFileName, let data = try? PhotoStorageService.data(for: fileName) {
        return data
    }
    if let storagePath = photo.storagePath {
        return try? await SupabaseManager.client.storage
            .from(SupabaseConfig.assetsBucket)
            .download(path: storagePath)
    }
    return nil
}

private final class DocPrCounter {
    private var value = 1
    func next() -> Int {
        defer { value += 1 }
        return value
    }
}

// MARK: - Document body

private final class DocxBodyBuilder {
    let images = DocxImageRelationships()
    private let docPrCounter = DocPrCounter()

    private let metaLabelStyle = RunStyle(font: DocxFont.montserrat, sizeHalfPoints: DocxFont.gridLabelSize, color: DocxColor.midGray, bold: true)
    private let metaValueStyle = RunStyle(font: DocxFont.montserrat, sizeHalfPoints: DocxFont.gridValueSize, color: DocxColor.navy)

    func build(report: FieldReport) async -> String {
        var xml = ""
        xml += titleBlock(report: report)
        xml += metadataGrid(report: report)
        // Identical condition to ReportPreviewView's general-notes section: the
        // per-report include switch suppresses the block on both surfaces
        // without touching the stored text.
        if report.includeGeneralNotes, let notes = report.generalNotes, !notes.isEmpty {
            xml += generalNotesBlock(notes)
        }
        xml += DocxTable.solidBar(widthTwips: DocxLayout.metaGridColumns.reduce(0, +), color: DocxColor.accentOrange)
        xml += DocxParagraph.make("")

        // Identical logic to ReportPreviewView's level-heading insertion (see
        // its comment for the full rationale): a heading bar precedes the
        // first item of each level, in the items' existing order, and an item
        // with no `levelName` gets its own "UNASSIGNED" heading only when it
        // follows a real level, and only once some real level heading has
        // already printed.
        var previousLevelName: String?? = nil
        var hasEmittedLevelHeading = false
        for item in report.sortedItems {
            if report.includeFloorReferences {
                if let headingText = levelHeadingText(
                    for: item.levelName,
                    previousLevelName: previousLevelName,
                    hasEmittedLevelHeading: hasEmittedLevelHeading
                ) {
                    xml += levelHeadingBlock(headingText)
                    if item.levelName != nil { hasEmittedLevelHeading = true }
                }
                previousLevelName = item.levelName
            }
            xml += await itemBlock(item: item, reportDisplayNumber: report.displayNumber, photoSize: report.photoSize)
            xml += DocxParagraph.make("", spacingAfterTwips: 80)
        }

        // Same row source and same gating as ReportPreviewView.openItemsSection:
        // items still open on a prior report merged with items cited into this
        // report via `itemReferences`, each numbered against its own report.
        let openItems = report.openAndReferencedItems
        if !openItems.isEmpty {
            xml += DocxTable.solidBar(widthTwips: DocxLayout.metaGridColumns.reduce(0, +), color: DocxColor.accentOrange)
            xml += openItemsHeading(report.openAndReferencedItemsHeading)
            xml += openItemsTable(items: openItems)
        }

        xml += sectionProperties()
        return xml
    }

    private func titleBlock(report: FieldReport) -> String {
        var xml = ""
        xml += DocxParagraph.simpleText(
            "FIELD REPORT",
            style: RunStyle(font: DocxFont.montserrat, sizeHalfPoints: DocxFont.titleSize, color: DocxColor.navy, bold: true)
        )
        xml += DocxParagraph.simpleText(
            "Construction Observation Report",
            style: RunStyle(font: DocxFont.montserrat, sizeHalfPoints: DocxFont.subtitleSize, color: DocxColor.midGray)
        )
        xml += DocxParagraph.simpleText(
            "REPORT NO.",
            style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.smallLabelSize, color: DocxColor.midGray, bold: true)
        )
        xml += DocxParagraph.simpleText(
            report.displayNumber,
            style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.reportNumberSize, color: DocxColor.accentOrange, bold: true),
            alignment: nil
        )
        xml += DocxParagraph.make("", spacingAfterTwips: 120)
        return xml
    }

    private func metadataGrid(report: FieldReport) -> String {
        let cols = DocxLayout.metaGridColumns
        var rows = ""
        rows += metaRow("CLIENT", report.project?.clientName ?? "", "PROJECT NO.", report.project?.number ?? "")
        rows += metaRow("PROJECT", report.project?.name ?? "", "REPORT BY", report.reporterName)
        rows += metaRow("REPORT NO.", report.displayNumber, "DATE", DisplayDate.long(report.reportDate))
        rows += metaRow("TIME", DisplayDate.time(report.startTime), "WEATHER", report.weatherSummary ?? "")
        rows += metaCopiesRow(report.copies ?? "")
        let table = DocxTable.make(gridColumnsTwips: cols, rowsXML: rows)
        return table + DocxParagraph.make("", spacingAfterTwips: 120)
    }

    /// The metadata grid is the one table the reference pads at 90/110 twips
    /// and vertically centers, so its cells don't take the shared defaults.
    private func metaCellStyle(widthTwips: Int, isLabel: Bool, gridSpan: Int? = nil) -> DocxCellStyle {
        DocxCellStyle(
            widthTwips: widthTwips,
            gridSpan: gridSpan,
            fillColor: isLabel ? DocxColor.lightGrayFill : nil,
            margins: .metadataGrid,
            verticalAlignment: "center"
        )
    }

    private func metaRow(_ label1: String, _ value1: String, _ label2: String, _ value2: String) -> String {
        let cols = DocxLayout.metaGridColumns
        let c1 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(label1, style: metaLabelStyle),
            style: metaCellStyle(widthTwips: cols[0], isLabel: true)
        )
        let c2 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(value1, style: metaValueStyle),
            style: metaCellStyle(widthTwips: cols[1], isLabel: false)
        )
        let c3 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(label2, style: metaLabelStyle),
            style: metaCellStyle(widthTwips: cols[2], isLabel: true)
        )
        let c4 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(value2, style: metaValueStyle),
            style: metaCellStyle(widthTwips: cols[3], isLabel: false)
        )
        return DocxTableRow.make(cellsXML: c1 + c2 + c3 + c4)
    }

    private func metaCopiesRow(_ value: String) -> String {
        let cols = DocxLayout.metaGridColumns
        let valueWidth = cols[1] + cols[2] + cols[3]
        let c1 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText("COPIES", style: metaLabelStyle),
            style: metaCellStyle(widthTwips: cols[0], isLabel: true)
        )
        let c2 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(value, style: metaValueStyle),
            style: metaCellStyle(widthTwips: valueWidth, isLabel: false, gridSpan: 3)
        )
        return DocxTableRow.make(cellsXML: c1 + c2)
    }

    private func generalNotesBlock(_ notes: String) -> String {
        let width = DocxLayout.metaGridColumns.reduce(0, +)
        let barCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                "GENERAL NOTES",
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.barLabelSize, color: DocxColor.white, bold: true)
            ),
            // Bordered like the body cell below it, as the reference's own
            // navy header cell is, so the two rows read as one boxed block
            // instead of a floating bar over a bordered body.
            style: DocxCellStyle(widthTwips: width, fillColor: DocxColor.navy)
        )
        let bodyCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                notes,
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.bodyTextSize, color: DocxColor.navy)
            ),
            style: DocxCellStyle(widthTwips: width, border: .solid(color: DocxColor.borderGray))
        )
        let table = DocxTable.make(
            gridColumnsTwips: [width],
            rowsXML: DocxTableRow.make(cellsXML: barCell) + DocxTableRow.make(cellsXML: bodyCell)
        )
        return table + DocxParagraph.make("", spacingAfterTwips: 120)
    }

    /// A floor/level heading bar, styled identically to `generalNotesBlock`'s
    /// navy bar (a one-column table so it prints full-width and boxed the
    /// same way), inserted ahead of the first item of each level. Also used
    /// for the synthetic "UNASSIGNED" heading - see `levelHeadingText`.
    ///
    /// Both the bar and the spacer paragraph after it keep-with-next, so the
    /// chain reaches the item's own header row and a heading can never be
    /// left alone at the foot of a page - the PDF gets the same guarantee by
    /// riding the heading inside the item's first segment.
    private func levelHeadingBlock(_ levelName: String) -> String {
        let width = DocxLayout.metaGridColumns.reduce(0, +)
        let barCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                levelName.uppercased(),
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.barLabelSize, color: DocxColor.white, bold: true),
                keepNext: true
            ),
            style: DocxCellStyle(widthTwips: width, fillColor: DocxColor.navy)
        )
        let table = DocxTable.make(gridColumnsTwips: [width], rowsXML: DocxTableRow.make(cellsXML: barCell, cantSplit: true))
        return table + DocxParagraph.make("", spacingAfterTwips: 80, keepNext: true)
    }

    /// Decides what heading text, if any, should precede an item with this
    /// `levelName`, given the previous item's level and whether a real level
    /// heading has already printed in this report. Identical logic to
    /// ReportPreviewView's copy: transitioning into a real level always
    /// headings; transitioning from a real level into "no floor" closes that
    /// section with an "UNASSIGNED" heading, but only once some real level
    /// has already opened one.
    private func levelHeadingText(for levelName: String?, previousLevelName: String??, hasEmittedLevelHeading: Bool) -> String? {
        guard previousLevelName == nil || previousLevelName! != levelName else { return nil }
        if let levelName { return levelName }
        return hasEmittedLevelHeading ? "UNASSIGNED" : nil
    }

    /// One line item as one table:
    ///
    ///   row 1        ITEM | number | title       (repeating header row)
    ///   row 2        location note | description (omitted when both blank)
    ///   rows 3...    location photos | description photo row 0, 1, 2 ...
    ///
    /// Every packed description photo row (ReportPhotoLayout.rows - the same
    /// packing the preview/PDF uses) is its own `cantSplit` table row, so Word
    /// can break a long item's page BETWEEN photo rows but never through a
    /// photo, and the ITEM header row repeats at the top of the continuation.
    /// Header and text rows keep-with-next so neither is stranded at the foot
    /// of a page away from the first photo row.
    private func itemBlock(item: FieldReportItem, reportDisplayNumber: String, photoSize: ReportPhotoSize) async -> String {
        let cols = DocxLayout.itemGridColumns
        // Rows 2+ merge the four grid columns into the 20/80 location +
        // description split; row 1 merges them differently (see DocxSpec).
        let locationWidth = DocxLayout.itemLocationColumnWidth
        let descriptionWidth = DocxLayout.itemDescriptionColumnWidth
        let fullWidth = DocxLayout.itemGridTotalWidth

        let itemLabelCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                "ITEM",
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.barLabelSize, color: DocxColor.white, bold: true),
                keepNext: true
            ),
            style: DocxCellStyle(widthTwips: cols[0], fillColor: DocxColor.accentOrange)
        )
        let numberCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                item.displayNumber(reportDisplayNumber: reportDisplayNumber),
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.itemNumberTitleSize, color: DocxColor.navy, bold: true),
                keepNext: true
            ),
            style: DocxCellStyle(widthTwips: cols[1] + cols[2], gridSpan: 2, fillColor: DocxColor.lightGrayFill)
        )
        let titleStyle = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.itemNumberTitleSize, color: DocxColor.navy, bold: true)
        var titleRuns = DocxRun.text(item.title, style: titleStyle)
        var titleRightTab: Int?
        if item.status != nil {
            // Flagged for follow-up (still open, or resolved on a later visit -
            // an older report re-exported must still show what was flagged then): a small orange-outlined tag pushed to the
            // cell's right edge by a right tab stop (cell width minus the
            // standard 100-twip side margins, less a hair for the box border).
            // Non-breaking spaces pad the text inside the box.
            titleRightTab = cols[3] - 2 * DocxCellMargins.standard.horizontalTwips - 40
            let tagStyle = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.gridLabelSize, color: DocxColor.accentOrange, bold: true, boxColor: DocxColor.accentOrange)
            titleRuns += DocxRun.tab() + DocxRun.text("\u{00A0}\u{2691} FOLLOW-UP\u{00A0}", style: tagStyle)
        }
        let titleCell = DocxTableCell.make(
            contentXML: DocxParagraph.make(titleRuns, keepNext: true, rightTabTwips: titleRightTab),
            style: DocxCellStyle(widthTwips: cols[3], fillColor: DocxColor.lightGrayFill)
        )
        let row1 = DocxTableRow.make(cellsXML: itemLabelCell + numberCell + titleCell, cantSplit: true, repeatsAsHeader: true)

        // One decision for every body row, taken from the property
        // ReportPreviewView reads too (FieldReportItem.showsLocationColumn -
        // see it for what "has a map" means and why). Deliberately shared
        // rather than re-derived per row: two independent gates could disagree
        // and print one row two-column over another full-width.
        let showsLocationColumn = item.showsLocationColumn

        // Blank means blank on both surfaces: an unfilled location note or
        // description prints as an empty cell, never a placeholder dash (which
        // read as "not applicable" rather than "not filled in yet"), and a row
        // with nothing at all in it isn't printed.
        let locationText = item.locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let descriptionText = item.itemDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let descriptionTextStyle = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.bodyTextSize, color: DocxColor.navy)
        var row2 = ""
        if !locationText.isEmpty || !descriptionText.isEmpty {
            if showsLocationColumn {
                let locationCell = DocxTableCell.make(
                    contentXML: DocxParagraph.simpleText(
                        locationText,
                        style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.smallLabelSize, color: DocxColor.midGray, bold: true),
                        keepNext: true
                    ),
                    style: DocxCellStyle(widthTwips: locationWidth, gridSpan: 2)
                )
                let descriptionCell = DocxTableCell.make(
                    contentXML: DocxParagraph.simpleText(descriptionText, style: descriptionTextStyle, keepNext: true),
                    style: DocxCellStyle(widthTwips: descriptionWidth, gridSpan: 2)
                )
                row2 = DocxTableRow.make(cellsXML: locationCell + descriptionCell, cantSplit: true)
            } else {
                let descriptionCell = DocxTableCell.make(
                    contentXML: DocxParagraph.simpleText(descriptionText, style: descriptionTextStyle, keepNext: true),
                    style: DocxCellStyle(widthTwips: fullWidth, gridSpan: 4)
                )
                row2 = DocxTableRow.make(cellsXML: descriptionCell, cantSplit: true)
            }
        }

        // Description photos, packed into rows by height exactly as the
        // preview packs them. U - the unit every ReportPhotoLayout fraction is
        // measured in - is the item table's full width; the column fractions
        // (0.78 / 0.98 of U) sit just inside the cells' usable widths once the
        // 100-twip left/right cell margins come off (7979 / 10024 twips).
        let unitTwips = CGFloat(fullWidth)
        let columnFraction = ReportPhotoLayout.columnFraction(showsLocationColumn: showsLocationColumn)
        let descriptionPhotos = await embeddedPhotos(item.photos(in: .description))
        let packedRows = ReportPhotoLayout.rows(
            aspectRatios: descriptionPhotos.map(\.aspectRatio),
            size: photoSize,
            columnFraction: columnFraction
        )
        let descriptionRowParagraphs: [String]
        if packedRows.isEmpty {
            descriptionRowParagraphs = [
                item.photos(in: .description).isEmpty
                    ? placeholderParagraph("[Insert site photo / detail photo]")
                    : DocxParagraph.make("")
            ]
        } else {
            descriptionRowParagraphs = packedRows.map { indices in
                let rowPhotos = indices.map { descriptionPhotos[$0] }
                let geometry = ReportPhotoLayout.rowGeometry(
                    aspectRatios: rowPhotos.map(\.aspectRatio),
                    size: photoSize,
                    columnFraction: columnFraction
                )
                let heightEMU = EMU.fromTwips(Int((geometry.height * unitTwips).rounded()))
                // Images on one line separated by a single plain space - the
                // packer budgets gapFraction*U (~80 twips) per gap, comfortably
                // more than a 9pt space, so a packed row never wraps in Word.
                let drawings = zip(rowPhotos, geometry.widths).map { photo, widthFraction in
                    DocxImage.inlineDrawing(
                        relID: photo.relID,
                        widthEMU: EMU.fromTwips(Int((widthFraction * unitTwips).rounded())),
                        heightEMU: heightEMU,
                        docPrID: docPrCounter.next()
                    )
                }
                return DocxParagraph.make(drawings.joined(separator: DocxRun.text(" ", style: .bodyText)))
            }
        }

        // Location photos stack one per paragraph at the location column's full
        // usable width; the column is too narrow (20%) to share a line.
        var locationCellXML = ""
        if showsLocationColumn {
            let locationPhotos = await embeddedPhotos(item.photos(in: .location))
            let usableWidthTwips = CGFloat(locationWidth - 2 * DocxCellMargins.standard.horizontalTwips)
            if locationPhotos.isEmpty {
                locationCellXML = item.photos(in: .location).isEmpty
                    ? placeholderParagraph("[Insert site photo]")
                    : DocxParagraph.make("")
            } else {
                locationCellXML = locationPhotos.enumerated().map { index, photo in
                    let drawing = DocxImage.inlineDrawing(
                        relID: photo.relID,
                        widthEMU: EMU.fromTwips(Int(usableWidthTwips.rounded())),
                        heightEMU: EMU.fromTwips(Int((usableWidthTwips / photo.aspectRatio).rounded())),
                        docPrID: docPrCounter.next()
                    )
                    // Same small seam as between description rows.
                    return DocxParagraph.make(drawing, spacingAfterTwips: index < locationPhotos.count - 1 ? 80 : nil)
                }.joined()
            }
        }

        var photoRows = ""
        let lastRow = descriptionRowParagraphs.count - 1
        for (rowIndex, paragraph) in descriptionRowParagraphs.enumerated() {
            // The stacked rows read as ONE dashed, padded band: no dashed line
            // between them, full padding only on the band's outer edges, and a
            // half-padding on each side of a seam so rows sit ~80 twips apart.
            var edges: DocxCellEdges = [.left, .right]
            if rowIndex == 0 { edges.insert(.top) }
            if rowIndex == lastRow { edges.insert(.bottom) }
            let margins = DocxCellMargins(
                topTwips: rowIndex == 0 ? DocxCellMargins.standard.topTwips : 40,
                bottomTwips: rowIndex == lastRow ? DocxCellMargins.standard.bottomTwips : 40,
                horizontalTwips: DocxCellMargins.standard.horizontalTwips
            )
            func photoCellStyle(width: Int, gridSpan: Int, verticalAlignment: String, merge: DocxVerticalMerge? = nil) -> DocxCellStyle {
                DocxCellStyle(
                    widthTwips: width,
                    gridSpan: gridSpan,
                    fillColor: DocxColor.nearWhiteFill,
                    border: .dashed(color: DocxColor.dashedBorderGray),
                    borderEdges: edges,
                    margins: margins,
                    verticalAlignment: verticalAlignment,
                    verticalMerge: merge
                )
            }

            var cells = ""
            if showsLocationColumn {
                // One vertically merged location cell beside all the photo
                // rows (restart here, continue below), so the location photos
                // sit beside the first description row instead of forcing it
                // to their height. A lone row keeps the reference's centering.
                let merge: DocxVerticalMerge? = lastRow == 0 ? nil : (rowIndex == 0 ? .restart : .continue)
                cells += DocxTableCell.make(
                    contentXML: rowIndex == 0 ? locationCellXML : DocxParagraph.make(""),
                    style: photoCellStyle(
                        width: locationWidth,
                        gridSpan: 2,
                        verticalAlignment: lastRow == 0 ? "center" : "top",
                        merge: merge
                    )
                )
                cells += DocxTableCell.make(
                    contentXML: paragraph,
                    style: photoCellStyle(width: descriptionWidth, gridSpan: 2, verticalAlignment: "center")
                )
            } else {
                // Nothing to say about this item's location - drop the column
                // entirely rather than showing a dashed placeholder that nothing
                // could ever fill; the description photos take the full row.
                cells += DocxTableCell.make(
                    contentXML: paragraph,
                    style: photoCellStyle(width: fullWidth, gridSpan: 4, verticalAlignment: "center")
                )
            }
            photoRows += DocxTableRow.make(cellsXML: cells, cantSplit: true)
        }

        return DocxTable.make(gridColumnsTwips: cols, rowsXML: row1 + row2 + photoRows)
    }

    private func placeholderParagraph(_ text: String) -> String {
        DocxParagraph.simpleText(
            text,
            style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.bodyTextSize, color: DocxColor.midGray),
            alignment: "center"
        )
    }

    private struct EmbeddedPhoto {
        let relID: String
        /// Width / height of the bytes actually embedded, so the printed frame
        /// matches the picture and nothing is stretched.
        let aspectRatio: CGFloat
    }

    /// Embeds each photo that has bytes available (local or Storage), in order;
    /// photos with no bytes anywhere are skipped, as before.
    private func embeddedPhotos(_ photos: [FieldReportItemPhoto]) async -> [EmbeddedPhoto] {
        var result: [EmbeddedPhoto] = []
        for photo in photos {
            guard let data = await imageData(for: photo) else { continue }
            // Full-res originals (up to ~6MB each) are never embedded as-is - a
            // 30-photo report would otherwise be ~100MB. Even a Large photo
            // prints well under ~1400px at 200dpi, so this is lossless in practice.
            let exportData = PhotoStorageService.downsampledJPEG(data: data, maxPixel: 1400, quality: 0.65) ?? data
            let pixelSize = UIImage(data: exportData)?.size ?? .zero
            let aspect = pixelSize.height > 0 ? pixelSize.width / pixelSize.height : ReportPhotoLayout.defaultAspectRatio
            let relID = images.addImage(data: exportData, fileExtension: "jpg")
            result.append(EmbeddedPhoto(relID: relID, aspectRatio: ReportPhotoLayout.sanitized(aspect)))
        }
        return result
    }

    private func openItemsHeading(_ text: String) -> String {
        DocxParagraph.simpleText(
            text,
            style: RunStyle(font: DocxFont.montserrat, sizeHalfPoints: DocxFont.openItemsHeadingSize, color: DocxColor.navy, bold: true),
            alignment: nil
        ) + DocxParagraph.make("", spacingAfterTwips: 80)
    }

    private func openItemsTable(items: [FieldReportItem]) -> String {
        let cols = DocxLayout.openItemsColumns
        let headerCell1 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                "Item",
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.openItemsRowSize, color: DocxColor.white, bold: true)
            ),
            style: DocxCellStyle(widthTwips: cols[0], fillColor: DocxColor.navy, border: .solid(color: DocxColor.borderGray))
        )
        let headerCell2 = DocxTableCell.make(
            contentXML: DocxParagraph.make(""),
            style: DocxCellStyle(widthTwips: cols[1], fillColor: DocxColor.navy, border: .solid(color: DocxColor.borderGray))
        )
        var rows = DocxTableRow.make(cellsXML: headerCell1 + headerCell2, justification: nil)

        let labelStyle = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.openItemsRowSize, color: DocxColor.midGray)
        for item in items {
            // Numbered against the item's OWN report, never the report being
            // exported - identical call to ReportPreviewView's, so a cited 003-05
            // prints as 003-05 in both surfaces.
            let originNumber = item.displayNumber(reportDisplayNumber: item.report?.displayNumber ?? "\u{2014}")
            let refText = "\(originNumber)\n\(DisplayDate.short(item.createdAt))"
            let detail = item.itemDescription?.isEmpty == false ? item.itemDescription! : item.title

            let c1 = DocxTableCell.make(
                contentXML: DocxParagraph.make(DocxRun.text(refText, style: labelStyle)),
                style: DocxCellStyle(widthTwips: cols[0], border: .solid(color: DocxColor.borderGray))
            )
            let c2 = DocxTableCell.make(
                contentXML: DocxParagraph.simpleText(detail, style: labelStyle),
                style: DocxCellStyle(widthTwips: cols[1], border: .solid(color: DocxColor.borderGray))
            )
            rows += DocxTableRow.make(cellsXML: c1 + c2, justification: nil)
        }

        return DocxTable.make(gridColumnsTwips: cols, rowsXML: rows, indentTwips: 280)
    }

    private func sectionProperties() -> String {
        """
        <w:sectPr>\
        <w:headerReference w:type="default" r:id="rIdHeader1"/>\
        <w:headerReference w:type="first" r:id="rIdHeader2"/>\
        <w:pgSz w:w="\(DocxLayout.pageWidth)" w:h="\(DocxLayout.pageHeight)"/>\
        <w:pgMar w:top="\(DocxLayout.marginTop)" w:right="\(DocxLayout.marginLeftRight)" \
        w:bottom="\(DocxLayout.marginBottom)" w:left="\(DocxLayout.marginLeftRight)" \
        w:header="\(DocxLayout.marginHeaderFooter)" w:footer="\(DocxLayout.marginHeaderFooter)" w:gutter="0"/>\
        <w:titlePg/>\
        </w:sectPr>
        """
    }
}

// MARK: - Headers

private final class DocxHeaderBuilder {
    let images: DocxImageRelationships

    init(mediaPrefix: String) {
        images = DocxImageRelationships(mediaPrefix: mediaPrefix)
    }

    func buildFirstPageHeader() -> String {
        guard let data = loadBundledImage(named: "letterhead-page1") else {
            return "<w:hdr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:p/></w:hdr>"
        }
        let relID = images.addImage(data: data, fileExtension: "png")
        let pixelSize = UIImage(data: data)?.size ?? CGSize(width: DocxLayout.pageWidth, height: DocxLayout.pageHeight)
        let drawing = DocxImage.behindDocDrawing(
            relID: relID,
            pixelSize: pixelSize,
            pageWidthEMU: EMU.fromTwips(DocxLayout.pageWidth),
            pageHeightEMU: EMU.fromTwips(DocxLayout.pageHeight),
            docPrID: 1
        )
        return XMLParts.headerWrapper(bodyXML: DocxParagraph.make(drawing))
    }

    func buildDefaultHeader(report: FieldReport) -> String {
        var drawingXML = ""
        if let data = loadBundledImage(named: "letterhead-page2plus") {
            let relID = images.addImage(data: data, fileExtension: "png")
            let pixelSize = UIImage(data: data)?.size ?? CGSize(width: DocxLayout.pageWidth, height: DocxLayout.pageHeight)
            drawingXML = DocxImage.behindDocDrawing(
                relID: relID,
                pixelSize: pixelSize,
                pageWidthEMU: EMU.fromTwips(DocxLayout.pageWidth),
                pageHeightEMU: EMU.fromTwips(DocxLayout.pageHeight),
                docPrID: 1
            )
        }

        let style = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.headerLineSize, color: DocxColor.midGray)
        let projectName = report.project?.name ?? ""
        let textRuns = DocxRun.text("Field Report \(report.displayNumber) | \(projectName) | Page ", style: style)
            + DocxRun.pageNumberField()
        let textParagraph = DocxParagraph.make(textRuns, alignment: "right")

        return XMLParts.headerWrapper(bodyXML: DocxParagraph.make(drawingXML) + textParagraph)
    }

    private func loadBundledImage(named name: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let data = try? Data(contentsOf: url) else { return nil }
        // Xcode's "Compress PNG Files" step rewrites bundled PNGs into Apple's
        // private CgBI variant (BGRA byte order, premultiplied alpha). Apple
        // decoders read it fine, but Word on Windows swaps red/blue — the orange
        // letterhead renders blue. Re-encode through UIKit so the .docx always
        // carries a standard PNG, even if that build setting is turned back on.
        return UIImage(data: data)?.pngData() ?? data
    }
}

enum DisplayDate {
    static func long(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMMM d, yyyy"
        return f.string(from: date)
    }

    static func short(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM/dd/yy"
        return f.string(from: date)
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f.string(from: date)
    }
}
