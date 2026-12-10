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
    /// Draws a thin box of this colour around the run (`<w:bdr>`) on a white
    /// fill. Adjacent runs with the same box merge into one, which is how the
    /// FOLLOW-UP tag is built.
    var boxColor: String? = nil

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

    /// A tab character, e.g. to jump to a paragraph's right-aligned tab stop.
    static func tab() -> String { "<w:r><w:tab/></w:r>" }

    static func runProperties(_ style: RunStyle) -> String {
        var parts = "<w:rFonts w:ascii=\"\(style.font)\" w:hAnsi=\"\(style.font)\" w:cs=\"\(style.font)\"/>"
        if style.bold { parts += "<w:b/>" }
        if style.italic { parts += "<w:i/>" }
        parts += "<w:color w:val=\"\(style.color)\"/>"
        parts += "<w:sz w:val=\"\(style.sizeHalfPoints)\"/><w:szCs w:val=\"\(style.sizeHalfPoints)\"/>"
        // CT_RPr order: ... sz, szCs, highlight, u, effect, bdr, shd.
        if let box = style.boxColor {
            parts += "<w:bdr w:val=\"single\" w:sz=\"8\" w:space=\"1\" w:color=\"\(box)\"/>"
            parts += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(DocxColor.white)\"/>"
        }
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
    /// - Parameter keepNext: `<w:keepNext/>` - Word keeps this paragraph on the
    ///   same page as the next one. Inside a table row it keeps the row with
    ///   the following row, which is how an item's header and text rows are
    ///   never left stranded at the foot of a page away from their photos.
    static func make(
        _ runsXML: String,
        alignment: String? = nil,
        spacingAfterTwips: Int? = nil,
        spacingBeforeTwips: Int? = nil,
        keepNext: Bool = false,
        rightTabTwips: Int? = nil
    ) -> String {
        // Child order is CT_PPr's sequence: keepNext ... tabs ... spacing ... jc.
        var inner = ""
        if keepNext { inner += "<w:keepNext/>" }
        if let rightTabTwips { inner += "<w:tabs><w:tab w:val=\"right\" w:pos=\"\(rightTabTwips)\"/></w:tabs>" }
        if spacingAfterTwips != nil || spacingBeforeTwips != nil {
            let after = spacingAfterTwips.map { "w:after=\"\($0)\"" } ?? ""
            let before = spacingBeforeTwips.map { "w:before=\"\($0)\"" } ?? ""
            inner += "<w:spacing \(before) \(after)/>"
        }
        if let alignment { inner += "<w:jc w:val=\"\(alignment)\"/>" }
        let pPr = inner.isEmpty ? "" : "<w:pPr>\(inner)</w:pPr>"
        return "<w:p>\(pPr)\(runsXML)</w:p>"
    }

    static func simpleText(_ text: String, style: RunStyle, alignment: String? = nil, keepNext: Bool = false) -> String {
        make(DocxRun.text(text, style: style), alignment: alignment, keepNext: keepNext)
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

/// Per-cell padding emitted as `<w:tcPr><w:tcMar>`. Declaring it explicitly
/// matters because Word and Pages otherwise fall back to their own undeclared
/// defaults, which differ between the two. The reference template
/// (FAA_Field_Report_Template.docx) uses exactly two values - 80/100 twips on
/// the line-item, general-notes and open-items tables and 90/110 on the
/// metadata grid - and carries no `<w:tcMar>` at all on its solid colour bars,
/// whose height comes from the row height alone.
struct DocxCellMargins {
    var topTwips: Int
    var bottomTwips: Int
    var horizontalTwips: Int

    init(verticalTwips: Int, horizontalTwips: Int) {
        self.init(topTwips: verticalTwips, bottomTwips: verticalTwips, horizontalTwips: horizontalTwips)
    }

    /// Separate top/bottom, for the stacked photo rows of a line item: the rows
    /// read as one padded band, so only the band's outer edges get the full
    /// vertical padding and the seams between rows share a smaller one.
    init(topTwips: Int, bottomTwips: Int, horizontalTwips: Int) {
        self.topTwips = topTwips
        self.bottomTwips = bottomTwips
        self.horizontalTwips = horizontalTwips
    }

    static let standard = DocxCellMargins(verticalTwips: 80, horizontalTwips: 100)
    static let metadataGrid = DocxCellMargins(verticalTwips: 90, horizontalTwips: 110)
}

/// Which of a cell's four border edges are drawn. Everything by default; a
/// line item's photo cells drop the top/bottom edges between their stacked
/// rows so the rows still look like one dashed box.
struct DocxCellEdges: OptionSet {
    let rawValue: Int
    static let top = DocxCellEdges(rawValue: 1 << 0)
    static let left = DocxCellEdges(rawValue: 1 << 1)
    static let bottom = DocxCellEdges(rawValue: 1 << 2)
    static let right = DocxCellEdges(rawValue: 1 << 3)
    static let all: DocxCellEdges = [.top, .left, .bottom, .right]
}

/// `w:vMerge` on a cell: `restart` opens a vertically merged cell, `continue`
/// extends the one above it into this row.
enum DocxVerticalMerge: String {
    case restart
    case `continue`
}

struct DocxCellStyle {
    var widthTwips: Int
    var gridSpan: Int? = nil
    var fillColor: String? = nil
    var border: CellBorderStyle = .solid(color: DocxColor.borderGray)
    /// Edges of `border` actually drawn. Omitted edges are left out of
    /// `<w:tcBorders>` entirely, which (with no table-level borders declared)
    /// prints no line there.
    var borderEdges: DocxCellEdges = .all
    var margins: DocxCellMargins? = .standard
    /// Only the metadata grid's cells and the line-item photo cells are
    /// vertically centered in the reference; everywhere else it leaves the
    /// default (top), so this stays nil unless a caller opts in.
    var verticalAlignment: String? = nil
    var verticalMerge: DocxVerticalMerge? = nil
}

enum DocxTableCell {
    static func make(contentXML: String, style: DocxCellStyle) -> String {
        var tcPr = "<w:tcW w:w=\"\(style.widthTwips)\" w:type=\"dxa\"/>"
        if let gridSpan = style.gridSpan {
            tcPr += "<w:gridSpan w:val=\"\(gridSpan)\"/>"
        }
        // CT_TcPr order: tcW, gridSpan, vMerge, tcBorders, shd, tcMar, vAlign.
        if let merge = style.verticalMerge {
            tcPr += "<w:vMerge w:val=\"\(merge.rawValue)\"/>"
        }
        if let border = style.border.xmlValAndColor {
            func edge(_ name: String, _ flag: DocxCellEdges) -> String {
                guard style.borderEdges.contains(flag) else { return "" }
                return "<w:\(name) w:val=\"\(border.val)\" w:sz=\"\(border.size)\" w:space=\"0\" w:color=\"\(border.color)\"/>"
            }
            let edges = edge("top", .top) + edge("left", .left) + edge("bottom", .bottom) + edge("right", .right)
            if !edges.isEmpty { tcPr += "<w:tcBorders>\(edges)</w:tcBorders>" }
        }
        if let fill = style.fillColor {
            tcPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/>"
        }
        if let margins = style.margins {
            tcPr += "<w:tcMar>" +
                "<w:top w:w=\"\(margins.topTwips)\" w:type=\"dxa\"/>" +
                "<w:left w:w=\"\(margins.horizontalTwips)\" w:type=\"dxa\"/>" +
                "<w:bottom w:w=\"\(margins.bottomTwips)\" w:type=\"dxa\"/>" +
                "<w:right w:w=\"\(margins.horizontalTwips)\" w:type=\"dxa\"/>" +
                "</w:tcMar>"
        }
        if let valign = style.verticalAlignment {
            tcPr += "<w:vAlign w:val=\"\(valign)\"/>"
        }
        return "<w:tc><w:tcPr>\(tcPr)</w:tcPr>\(contentXML)</w:tc>"
    }
}

enum DocxTableRow {
    /// - Parameters:
    ///   - cantSplit: keeps the row whole across a page break. The reference
    ///     sets it on every line-item row, which is what stops a photo row from
    ///     being sliced in half by pagination.
    ///   - repeatsAsHeader: `<w:tblHeader/>` - Word reprints the row at the top
    ///     of each page the table continues onto. Only meaningful on a table's
    ///     leading rows; a line item uses it on its ITEM row so an item split
    ///     between photo rows still says which item it is on the next page.
    ///   - justification: row alignment. Centered to pair with `tblPr`'s own
    ///     `<w:jc w:val="center"/>`, as the reference does on its centered
    ///     tables. Pass nil for a table positioned with `tblInd` instead (the
    ///     reference's open-items table has no `trPr` at all), since a centered
    ///     row would otherwise fight the left indent.
    static func make(
        cellsXML: String,
        heightTwips: Int? = nil,
        cantSplit: Bool = false,
        repeatsAsHeader: Bool = false,
        justification: String? = "center"
    ) -> String {
        // Child order follows the reference and the schema's listing order:
        // cantSplit, trHeight, tblHeader, jc.
        var trPr = ""
        if cantSplit { trPr += "<w:cantSplit/>" }
        if let heightTwips {
            trPr += "<w:trHeight w:val=\"\(heightTwips)\" w:hRule=\"atLeast\"/>"
        }
        if repeatsAsHeader { trPr += "<w:tblHeader/>" }
        if let justification { trPr += "<w:jc w:val=\"\(justification)\"/>" }
        let trPrXML = trPr.isEmpty ? "" : "<w:trPr>\(trPr)</w:trPr>"
        return "<w:tr>\(trPrXML)\(cellsXML)</w:tr>"
    }
}

enum DocxTable {
    static func make(gridColumnsTwips: [Int], rowsXML: String, indentTwips: Int? = nil) -> String {
        let gridXML = gridColumnsTwips.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        // Matches the reference template's own tblPr exactly: `tblW type="auto"
        // w="0"` (not a computed dxa total - the fixed-width behavior comes from
        // tblLayout + tblGrid + each cell's own tcW, not from tblW), `jc="center"`,
        // and `tblLook` fully specified. Declaring a large dxa tblW while ALSO
        // relying on tblLayout=fixed is redundant at best; matching the
        // known-correct reference byte-for-byte removes that as a variable.
        var tblPr = "<w:tblW w:w=\"0\" w:type=\"auto\"/>"
        if let indentTwips {
            tblPr += "<w:tblInd w:w=\"\(indentTwips)\" w:type=\"dxa\"/>"
        } else {
            tblPr += "<w:jc w:val=\"center\"/>"
        }
        tblPr += "<w:tblLayout w:type=\"fixed\"/>"
        tblPr += "<w:tblLook w:val=\"04A0\" w:firstRow=\"1\" w:lastRow=\"0\" w:firstColumn=\"1\" w:lastColumn=\"0\" w:noHBand=\"0\" w:noVBand=\"1\"/>"
        return "<w:tbl><w:tblPr>\(tblPr)</w:tblPr><w:tblGrid>\(gridXML)</w:tblGrid>\(rowsXML)</w:tbl>"
    }

    /// A single full-width cell filled with a solid color - used for the orange divider bars.
    /// `margins: nil` matches the reference's own bar cells, which declare no
    /// `<w:tcMar>`: any padding here would stack on top of `heightTwips` and
    /// make the bar thicker than the reference's.
    static func solidBar(widthTwips: Int, color: String, heightTwips: Int = 260) -> String {
        let cell = DocxTableCell.make(
            contentXML: DocxParagraph.make(""),
            style: DocxCellStyle(widthTwips: widthTwips, fillColor: color, border: .none, margins: nil)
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
    /// Every part's images share one word/media folder, but each part counts
    /// from 1. Without a per-part prefix the two letterhead headers both wrote
    /// word/media/image1_1.png - two zip entries with one name - so Word could
    /// show one letterhead on every page or flag the file as damaged.
    private let mediaPrefix: String

    init(mediaPrefix: String = "image") {
        self.mediaPrefix = mediaPrefix
    }

    func addImage(data: Data, fileExtension: String) -> String {
        counter += 1
        let relID = "rIdImg\(counter)"
        let fileName = "\(mediaPrefix)\(counter)_\(embeds.count + 1).\(fileExtension)"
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
        return inlineDrawing(relID: relID, widthEMU: width, heightEMU: height, docPrID: docPrID)
    }

    /// One inline image at an explicit size - the caller has already worked
    /// out both dimensions (the line-item photo grid sizes by height, see
    /// ReportPhotoLayout).
    static func inlineDrawing(relID: String, widthEMU width: Int, heightEMU height: Int, docPrID: Int) -> String {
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
