//
//  DocxSpec.swift
//  FA Tools
//
//  Exact measurements/colors/fonts extracted from FAA_Field_Report_Template.docx.
//  Keep in sync with FAColor in Design/FATheme.swift (same palette, different
//  representation: hex strings here for XML attributes, SwiftUI Color there).
//

import Foundation

enum DocxColor {
    static let accentOrange = "E66A1A"
    static let navy = "1F2937"
    static let midGray = "6B7280"
    static let lightGrayFill = "F3F4F6"
    static let nearWhiteFill = "F9FAFB"
    static let borderGray = "D1D5DB"
    static let dashedBorderGray = "9CA3AF"
    static let white = "FFFFFF"
}

enum DocxLayout {
    // Page: Letter, in twips (1/1440 inch)
    static let pageWidth = 12240
    static let pageHeight = 15840
    static let marginTop = 1440
    static let marginLeftRight = 792
    static let marginBottom = 1530
    static let marginHeaderFooter = 720

    // Metadata grid columns
    static let metaGridColumns = [1512, 3960, 1512, 3671]

    // Line item block columns: [ITEM label] [number/title] [description]
    // col1+col2 are merged (gridSpan=2) in rows 2 and 3
    static let itemGridColumns = [1296, 1584, 7344]
    static let itemGridMergedWidth = 1296 + 1584 // 2880

    // Open items table columns
    static let openItemsColumns = [2160, 8100]

    static let borderSizeStandard = 6 // 0.5pt, in eighths-of-a-point
    static let borderSizeDashed = 6
}

enum DocxFont {
    static let montserrat = "Montserrat"
    static let arial = "Arial"

    // Sizes in half-points (docx convention): value * 2 = pt
    static let titleSize = 48        // 24pt
    static let subtitleSize = 18     // 9pt (Normal default, explicit here for clarity)
    static let reportNumberSize = 48 // 24pt
    static let gridLabelSize = 15    // 7.5pt
    static let gridValueSize = 18    // 9pt
    static let barLabelSize = 16     // 8pt
    static let bodyTextSize = 18     // 9pt
    static let itemNumberTitleSize = 20 // 10pt
    static let smallLabelSize = 16   // 8pt
    static let openItemsHeadingSize = 22 // 11pt
    static let openItemsRowSize = 16 // 8pt
    static let headerLineSize = 16   // 8pt
}
