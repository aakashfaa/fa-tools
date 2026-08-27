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

    // Line item block columns. Four grid columns, because the header row and the
    // two body rows merge them differently:
    //   row 1: [ITEM label 1296] [number 749+835] [title 7344]
    //   rows 2-3: [location 1296+749] [description 835+7344]
    // The body split is deliberately 20/80 of the 10224-twip table (2045/8179),
    // matching ReportPreviewView's ItemRowLayout so the description photo prints
    // at the same fraction of the row on both surfaces. When an item has no
    // location column at all the description cell spans all four (100%).
    static let itemGridColumns = [1296, 749, 835, 7344]
    static let itemGridTotalWidth = 1296 + 749 + 835 + 7344 // 10224
    static let itemLocationColumnWidth = 1296 + 749 // 2045 = 20%
    static let itemDescriptionColumnWidth = 835 + 7344 // 8179 = 80%

    // Open items table columns
    static let openItemsColumns = [2160, 8100]

    // Border widths in eighths of a point, as the reference declares them:
    // solid cell borders at sz=6, the photo cells' dashed borders at sz=8.
    static let borderSizeStandard = 6
    static let borderSizeDashed = 8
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
