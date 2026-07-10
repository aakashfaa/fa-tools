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

        let header2 = DocxHeaderBuilder()
        let header2XML = header2.buildFirstPageHeader()
        let header2RelsXML = XMLParts.headerRels(imageEmbeds: header2.images.embeds)

        let header1 = DocxHeaderBuilder()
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
        if let notes = report.generalNotes, !notes.isEmpty {
            xml += generalNotesBlock(notes)
        }
        xml += DocxTable.solidBar(widthTwips: DocxLayout.metaGridColumns.reduce(0, +), color: DocxColor.accentOrange)
        xml += DocxParagraph.make("")

        for item in report.sortedItems {
            xml += await itemBlock(item: item, reportDisplayNumber: report.displayNumber)
            xml += DocxParagraph.make("", spacingAfterTwips: 80)
        }

        let openItems = report.openItemsFromPriorVisits
        if !openItems.isEmpty {
            xml += DocxTable.solidBar(widthTwips: DocxLayout.metaGridColumns.reduce(0, +), color: DocxColor.accentOrange)
            xml += openItemsHeading()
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

    private func metaRow(_ label1: String, _ value1: String, _ label2: String, _ value2: String) -> String {
        let cols = DocxLayout.metaGridColumns
        let c1 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(label1, style: metaLabelStyle),
            style: DocxCellStyle(widthTwips: cols[0], fillColor: DocxColor.lightGrayFill)
        )
        let c2 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(value1, style: metaValueStyle),
            style: DocxCellStyle(widthTwips: cols[1])
        )
        let c3 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(label2, style: metaLabelStyle),
            style: DocxCellStyle(widthTwips: cols[2], fillColor: DocxColor.lightGrayFill)
        )
        let c4 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(value2, style: metaValueStyle),
            style: DocxCellStyle(widthTwips: cols[3])
        )
        return DocxTableRow.make(cellsXML: c1 + c2 + c3 + c4)
    }

    private func metaCopiesRow(_ value: String) -> String {
        let cols = DocxLayout.metaGridColumns
        let valueWidth = cols[1] + cols[2] + cols[3]
        let c1 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText("COPIES", style: metaLabelStyle),
            style: DocxCellStyle(widthTwips: cols[0], fillColor: DocxColor.lightGrayFill)
        )
        let c2 = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(value, style: metaValueStyle),
            style: DocxCellStyle(widthTwips: valueWidth, gridSpan: 3)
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
            style: DocxCellStyle(widthTwips: width, fillColor: DocxColor.navy, border: .none)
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

    private func itemBlock(item: FieldReportItem, reportDisplayNumber: String) async -> String {
        let cols = DocxLayout.itemGridColumns
        let mergedWidth = DocxLayout.itemGridMergedWidth

        let itemLabelCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                "ITEM",
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.barLabelSize, color: DocxColor.white, bold: true)
            ),
            style: DocxCellStyle(widthTwips: cols[0], fillColor: DocxColor.accentOrange)
        )
        let numberCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                item.displayNumber(reportDisplayNumber: reportDisplayNumber),
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.itemNumberTitleSize, color: DocxColor.navy, bold: true)
            ),
            style: DocxCellStyle(widthTwips: cols[1], fillColor: DocxColor.lightGrayFill)
        )
        let titleCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                item.title,
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.itemNumberTitleSize, color: DocxColor.navy, bold: true)
            ),
            style: DocxCellStyle(widthTwips: cols[2], fillColor: DocxColor.lightGrayFill)
        )
        let row1 = DocxTableRow.make(cellsXML: itemLabelCell + numberCell + titleCell)

        let locationCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                item.locationDetail ?? "",
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.smallLabelSize, color: DocxColor.midGray, bold: true)
            ),
            style: DocxCellStyle(widthTwips: mergedWidth, gridSpan: 2)
        )
        let descriptionCell = DocxTableCell.make(
            contentXML: DocxParagraph.simpleText(
                item.itemDescription ?? "",
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.bodyTextSize, color: DocxColor.navy)
            ),
            style: DocxCellStyle(widthTwips: cols[2])
        )
        let row2 = DocxTableRow.make(cellsXML: locationCell + descriptionCell)

        let locationPhotosXML = await photoCellParagraph(
            photos: item.photos(in: .location),
            maxWidthEMU: EMU.fromTwips((mergedWidth - 300) / 2),
            placeholder: "[Insert site photo]"
        )
        let descriptionPhotosXML = await photoCellParagraph(
            photos: item.photos(in: .description),
            maxWidthEMU: EMU.fromTwips((cols[2] - 300) / 2),
            placeholder: "[Insert site photo / detail photo]"
        )
        let locationPhotoCell = DocxTableCell.make(
            contentXML: locationPhotosXML,
            style: DocxCellStyle(widthTwips: mergedWidth, gridSpan: 2, fillColor: DocxColor.nearWhiteFill, border: .dashed(color: DocxColor.dashedBorderGray))
        )
        let descriptionPhotoCell = DocxTableCell.make(
            contentXML: descriptionPhotosXML,
            style: DocxCellStyle(widthTwips: cols[2], fillColor: DocxColor.nearWhiteFill, border: .dashed(color: DocxColor.dashedBorderGray))
        )
        let row3 = DocxTableRow.make(cellsXML: locationPhotoCell + descriptionPhotoCell)

        return DocxTable.make(gridColumnsTwips: cols, rowsXML: row1 + row2 + row3)
    }

    private func photoCellParagraph(photos: [FieldReportItemPhoto], maxWidthEMU: Int, placeholder: String) async -> String {
        guard !photos.isEmpty else {
            return DocxParagraph.simpleText(
                placeholder,
                style: RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.bodyTextSize, color: DocxColor.midGray),
                alignment: "center"
            )
        }
        var runsXML = ""
        for photo in photos {
            guard let data = await imageData(for: photo) else { continue }
            let pixelSize = UIImage(data: data)?.size ?? CGSize(width: 4, height: 3)
            let relID = images.addImage(data: data, fileExtension: "jpg")
            runsXML += DocxImage.inlineDrawing(relID: relID, pixelSize: pixelSize, maxWidthEMU: maxWidthEMU, docPrID: docPrCounter.next())
        }
        return DocxParagraph.make(runsXML)
    }

    private func openItemsHeading() -> String {
        DocxParagraph.simpleText(
            "Open Items from Prior Site Visits",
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
        var rows = DocxTableRow.make(cellsXML: headerCell1 + headerCell2)

        let labelStyle = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.openItemsRowSize, color: DocxColor.midGray)
        for item in items {
            let originReportNumber = item.report?.displayNumber ?? "\u{2014}"
            let refText = "\(originReportNumber)-\(item.itemNumber.map { String(format: "%02d", $0) } ?? "--")\n\(DisplayDate.short(item.createdAt))"
            let detail = item.itemDescription?.isEmpty == false ? item.itemDescription! : item.title

            let c1 = DocxTableCell.make(
                contentXML: DocxParagraph.make(DocxRun.text(refText, style: labelStyle)),
                style: DocxCellStyle(widthTwips: cols[0], border: .solid(color: DocxColor.borderGray))
            )
            let c2 = DocxTableCell.make(
                contentXML: DocxParagraph.simpleText(detail, style: labelStyle),
                style: DocxCellStyle(widthTwips: cols[1], border: .solid(color: DocxColor.borderGray))
            )
            rows += DocxTableRow.make(cellsXML: c1 + c2)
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
    let images = DocxImageRelationships()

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
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return try? Data(contentsOf: url)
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
