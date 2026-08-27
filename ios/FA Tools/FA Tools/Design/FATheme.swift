//
//  FATheme.swift
//  FA Tools
//
//  Brand palette and typography, matching FAA_Field_Report_Template.docx exactly.
//  App is light-mode only (see INFOPLIST_KEY_UIUserInterfaceStyle in project settings).
//

import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}

/// Colors extracted directly from FAA_Field_Report_Template.docx (see plan's
/// "Template fidelity" spec). Keep these in sync with `DocxSpec.swift`.
enum FAColor {
    /// #E66A1A - accent orange: divider bars, ITEM cell, report-number text
    static let accentOrange = Color(hex: 0xE66A1A)
    /// #F47324 - logo-only orange, baked into the letterhead raster images
    static let logoOrange = Color(hex: 0xF47324)
    /// #1F2937 - navy: GENERAL NOTES bar, Open Items header, primary body text
    static let navy = Color(hex: 0x1F2937)
    /// #6B7280 - mid gray: labels, secondary text
    static let midGray = Color(hex: 0x6B7280)
    /// #F3F4F6 - light gray fill: grid label cells, item-number/title cells
    static let lightGrayFill = Color(hex: 0xF3F4F6)
    /// #F9FAFB - near-white fill: photo placeholder cells
    static let nearWhiteFill = Color(hex: 0xF9FAFB)
    /// #D1D5DB - standard border
    static let borderGray = Color(hex: 0xD1D5DB)
    /// #9CA3AF - dashed border, photo cells only
    static let dashedBorderGray = Color(hex: 0x9CA3AF)

    static let white = Color.white
    static let appBackground = Color.white
    static let destructive = Color(hex: 0xDC2626)
}

/// The Montserrat weight axis value ('wght'), used with the bundled variable font.
enum FAWeight: CGFloat {
    case light = 300
    case regular = 400
    case medium = 500
    case semibold = 600
    case bold = 700
    case extrabold = 800
}

enum FAFont {
    /// PostScript family name baked into Montserrat-Variable.ttf's `name` table.
    private static let montserratFamily = "Montserrat"
    private static let wghtAxisTag: UInt32 = 0x77676874 // 'wght' as a four-char code

    static func montserrat(_ size: CGFloat, _ weight: FAWeight = .regular) -> Font {
        Font(montserratUIFont(size, weight))
    }

    static func montserratUIFont(_ size: CGFloat, _ weight: FAWeight = .regular) -> UIFont {
        guard let base = UIFont(name: montserratFamily, size: size) else {
            return .systemFont(ofSize: size, weight: .regular)
        }
        let variationAttribute = UIFontDescriptor.AttributeName(rawValue: "NSCTFontVariationAttribute")
        let descriptor = base.fontDescriptor.addingAttributes([
            variationAttribute: [wghtAxisTag: weight.rawValue]
        ])
        return UIFont(descriptor: descriptor, size: size)
    }

    /// Arial is an iOS system font; used for template body/label text per the spec.
    static func arial(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Arial-BoldMT" : "ArialMT", size: size)
    }
}

/// Semantic type styles used across the app (distinct from the exact per-cell
/// styling used inside DocxSpec for the generated Word document).
enum FATextStyle {
    static let screenTitle = FAFont.montserrat(28, .extrabold)
    static let sectionTitle = FAFont.montserrat(20, .bold)
    static let cardTitle = FAFont.montserrat(17, .semibold)
    static let body = FAFont.montserrat(15, .regular)
    static let bodyBold = FAFont.montserrat(15, .semibold)
    static let label = FAFont.montserrat(13, .semibold)
    static let caption = FAFont.montserrat(12, .medium)
    static let button = FAFont.montserrat(16, .bold)
}

struct FAPrimaryButtonStyle: ButtonStyle {
    var isDestructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(FATextStyle.button)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(isDestructive ? FAColor.destructive : FAColor.accentOrange)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct FASecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(FATextStyle.button)
            .foregroundStyle(FAColor.navy)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(FAColor.lightGrayFill)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct FACard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .background(FAColor.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(FAColor.borderGray, lineWidth: 1)
            )
    }
}

extension View {
    func faaFieldStyle() -> some View {
        self
            .font(FATextStyle.body)
            .padding(14)
            .background(FAColor.lightGrayFill)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
