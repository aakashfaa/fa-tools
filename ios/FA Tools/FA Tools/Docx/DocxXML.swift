//
//  DocxXML.swift
//  FA Tools
//
//  Low-level WordprocessingML (OOXML) building blocks: runs, paragraphs,
//  table cells/rows/tables, and inline images. Hand-written against the
//  schema (not a template find/replace) because FAA_Field_Report_Template.docx's
//  placeholders are plain text runs with no content controls/fields to bind to,
//  and because the report has variable-length content (N items, N photos/slot,
//  multi-page pagination) a static template can't express.
//

import Foundation
import UIKit

enum XMLEscape {
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for char in text {
            switch char {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default: result.append(char)
            }
        }
        return result
    }
}

struct RunStyle {
    var font: String = DocxFont.arial
    var sizeHalfPoints: Int = DocxFont.bodyTextSize
    var color: String = DocxColor.navy
    var bold: Bool = false
    var italic: Bool = false

    static let bodyText = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.bodyTextSize, color: DocxColor.navy)
    static let smallLabel = RunStyle(font: DocxFont.arial, sizeHalfPoints: DocxFont.smallLabelSize, color: DocxColor.midGray, bold: true)
}

enum DocxRun {
    /// A single text run. Multiple runs are separated by `<w:br/>` when text contains "\n".
    static func text(_ value: String, style: RunStyle) -> String {
        let lines = value.isEmpty ? [""] : value.components(separatedBy: "\n")
        let rPr = runProperties(style)
        let runs = lines.enumerated().map { index, line -> String in
            let br = index > 0 ? "<w:br/>" : ""
            return "<w:r>\(rPr)\(br)<w:t xml:space=\"preserve\">\(XMLEscape.escape(line))</w:t></w:r>"
        }
        return runs.joined()
    }

    static func runProperties(_ style: RunStyle) -> String {
        var parts = "<w:rFonts w:ascii=\"\(style.font)\" w:hAnsi=\"\(style.font)\" w:cs=\"\(style.font)\"/>"
        if style.bold { parts += "<w:b/>" }
        if style.italic { parts += "<w:i/>" }
        parts += "<w:color w:val=\"\(style.color)\"/>"
        parts += "<w:sz w:val=\"\(style.sizeHalfPoints)\"/><w:szCs w:val=\"\(style.sizeHalfPoints)\"/>"
        return "<w:rPr>\(parts)</w:rPr>"
    }

    /// A real PAGE field run, e.g. for "Page X" headers that must update per-page.
    static func pageNumberField() -> String {
        """
        <w:r><w:fldChar w:fldCharType="begin"/></w:r>\
        <w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>\
        <w:r><w:fldChar w:fldCharType="separate"/></w:r>\
        <w:r><w:t>1</w:t></w:r>\
        <w:r><w:fldChar w:fldCharType="end"/></w:r>
        """
    }
}

enum DocxParagraph {
    static func make(
        _ runsXML: String,
        alignment: String? = nil,
        spacingAfterTwips: Int? = nil,
        spacingBeforeTwips: Int? = nil
    ) -> String {
        var pPr = ""
        if alignment != nil || spacingAfterTwips != nil || spacingBeforeTwips != nil {
            var inner = ""
            if let alignment { inner += "<w:jc w:val=\"\(alignment)\"/>" }
            if spacingAfterTwips != nil || spacingBeforeTwips != nil {
                let after = spacingAfterTwips.map { "w:after=\"\($0)\"" } ?? ""
                let before = spacingBeforeTwips.map { "w:before=\"\($0)\"" } ?? ""
                inner += "<w:spacing \(before) \(after)/>"
            }
            pPr = "<w:pPr>\(inner)</w:pPr>"
        }
        return "<w:p>\(pPr)\(runsXML)</w:p>"
    }

    static func simpleText(_ text: String, style: RunStyle, alignment: String? = nil) -> String {
        make(DocxRun.text(text, style: style), alignment: alignment)
    }
}

enum CellBorderStyle {
    case none
    case solid(color: String, sizeEighthPoints: Int = DocxLayout.borderSizeStandard)
    case dashed(color: String, sizeEighthPoints: Int = DocxLayout.borderSizeDashed)

    var xmlValAndColor: (val: String, size: Int, color: String)? {
        switch self {
        case .none: return nil
        case .solid(let color, let size): return ("single", size, color)
        case .dashed(let color, let size): return ("dashed", size, color)
        }
    }
}

struct DocxCellStyle {
    var widthTwips: Int
    var gridSpan: Int? = nil
    var fillColor: String? = nil
    var border: CellBorderStyle = .solid(color: DocxColor.borderGray)
    var verticalAlignment: String? = nil // "center", "top"
}

enum DocxTableCell {
    static func make(contentXML: String, style: DocxCellStyle) -> String {
        var tcPr = "<w:tcW w:w=\"\(style.widthTwips)\" w:type=\"dxa\"/>"
        if let gridSpan = style.gridSpan {
            tcPr += "<w:gridSpan w:val=\"\(gridSpan)\"/>"
        }
        if let border = style.border.xmlValAndColor {
            let edge = "<w:top w:val=\"\(border.val)\" w:sz=\"\(border.size)\" w:space=\"0\" w:color=\"\(border.color)\"/>" +
                "<w:left w:val=\"\(border.val)\" w:sz=\"\(border.size)\" w:space=\"0\" w:color=\"\(border.color)\"/>" +
                "<w:bottom w:val=\"\(border.val)\" w:sz=\"\(border.size)\" w:space=\"0\" w:color=\"\(border.color)\"/>" +
                "<w:right w:val=\"\(border.val)\" w:sz=\"\(border.size)\" w:space=\"0\" w:color=\"\(border.color)\"/>"
            tcPr += "<w:tcBorders>\(edge)</w:tcBorders>"
        }
        if let fill = style.fillColor {
            tcPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/>"
        }
        if let valign = style.verticalAlignment {
            tcPr += "<w:vAlign w:val=\"\(valign)\"/>"
        }
        return "<w:tc><w:tcPr>\(tcPr)</w:tcPr>\(contentXML)</w:tc>"
    }
}

enum DocxTableRow {
    static func make(cellsXML: String, heightTwips: Int? = nil) -> String {
        var trPr = ""
        if let heightTwips {
            trPr = "<w:trPr><w:trHeight w:val=\"\(heightTwips)\" w:hRule=\"atLeast\"/></w:trPr>"
        }
        return "<w:tr>\(trPr)\(cellsXML)</w:tr>"
    }
}

enum DocxTable {
    static func make(gridColumnsTwips: [Int], rowsXML: String, indentTwips: Int? = nil) -> String {
        let totalWidth = gridColumnsTwips.reduce(0, +)
        let gridXML = gridColumnsTwips.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        var tblPr = "<w:tblW w:w=\"\(totalWidth)\" w:type=\"dxa\"/>"
        if let indentTwips {
            tblPr += "<w:tblInd w:w=\"\(indentTwips)\" w:type=\"dxa\"/>"
        }
        tblPr += "<w:tblLayout w:type=\"fixed\"/>"
        return "<w:tbl><w:tblPr>\(tblPr)</w:tblPr><w:tblGrid>\(gridXML)</w:tblGrid>\(rowsXML)</w:tbl>"
    }

    /// A single full-width cell filled with a solid color - used for the orange divider bars.
    static func solidBar(widthTwips: Int, color: String, heightTwips: Int = 260) -> String {
        let cell = DocxTableCell.make(
            contentXML: DocxParagraph.make(""),
            style: DocxCellStyle(widthTwips: widthTwips, fillColor: color, border: .none)
        )
        let row = DocxTableRow.make(cellsXML: cell, heightTwips: heightTwips)
        return make(gridColumnsTwips: [widthTwips], rowsXML: row)
    }
}

/// Tracks embedded images for one document part (document.xml, header1.xml, ...),
/// assigning relationship IDs and collecting the bytes to add to word/media.
final class DocxImageRelationships {
    struct Embed {
        let relID: String
        let mediaFileName: String
        let data: Data
    }

    private(set) var embeds: [Embed] = []
    private var counter = 0

    func addImage(data: Data, fileExtension: String) -> String {
        counter += 1
        let relID = "rIdImg\(counter)"
        let fileName = "image\(counter)_\(embeds.count + 1).\(fileExtension)"
        embeds.append(Embed(relID: relID, mediaFileName: fileName, data: data))
        return relID
    }
}

enum DocxImage {
    /// One inline image sized to fit within `maxWidthEMU`, preserving aspect ratio.
    static func inlineDrawing(relID: String, pixelSize: CGSize, maxWidthEMU: Int, docPrID: Int) -> String {
        let width: Int
        let height: Int
        if pixelSize.width > 0, pixelSize.height > 0 {
            let aspect = pixelSize.height / pixelSize.width
            width = maxWidthEMU
            height = Int(CGFloat(maxWidthEMU) * aspect)
        } else {
            width = maxWidthEMU
            height = maxWidthEMU
        }

        return """
        <w:r><w:drawing>\
        <wp:inline distT="0" distB="0" distL="0" distR="0">\
        <wp:extent cx="\(width)" cy="\(height)"/>\
        <wp:effectExtent l="0" t="0" r="0" b="0"/>\
        <wp:docPr id="\(docPrID)" name="Picture \(docPrID)"/>\
        <wp:cNvGraphicFramePr><a:graphicFrameLocks xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" noChangeAspect="1"/></wp:cNvGraphicFramePr>\
        <a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\
        <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:nvPicPr><pic:cNvPr id="\(docPrID)" name="Picture \(docPrID)"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip r:embed="\(relID)" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(width)" cy="\(height)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
        </pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
        """
    }

    /// A full-bleed background image behind text (used for the letterhead pages).
    static func behindDocDrawing(relID: String, pixelSize: CGSize, pageWidthEMU: Int, pageHeightEMU: Int, docPrID: Int) -> String {
        """
        <w:r><w:drawing>\
        <wp:anchor distT="0" distB="0" distL="0" distR="0" simplePos="0" relativeHeight="0" \
        behindDoc="1" locked="1" layoutInCell="0" allowOverlap="1">\
        <wp:simplePos x="0" y="0"/>\
        <wp:positionH relativeFrom="page"><wp:posOffset>0</wp:posOffset></wp:positionH>\
        <wp:positionV relativeFrom="page"><wp:posOffset>0</wp:posOffset></wp:positionV>\
        <wp:extent cx="\(pageWidthEMU)" cy="\(pageHeightEMU)"/>\
        <wp:effectExtent l="0" t="0" r="0" b="0"/>\
        <wp:wrapNone/>\
        <wp:docPr id="\(docPrID)" name="Letterhead"/>\
        <wp:cNvGraphicFramePr/>\
        <a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\
        <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:nvPicPr><pic:cNvPr id="\(docPrID)" name="Letterhead"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip r:embed="\(relID)" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(pageWidthEMU)" cy="\(pageHeightEMU)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
        </pic:pic></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>
        """
    }
}

enum EMU {
    static let perInch = 914_400
    static let perTwip = 635 // 914400 / 1440
    static func fromTwips(_ twips: Int) -> Int { twips * perTwip }
}
