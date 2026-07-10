//
//  FontRegistrar.swift
//  FA Tools
//
//  Registers the bundled Montserrat variable font with Core Text at launch.
//  Done programmatically instead of via the Info.plist UIAppFonts array so a
//  single variable-font file covers every weight FAFont needs.
//

import CoreText
import Foundation

enum FontRegistrar {
    private static var didRegister = false

    static func registerBundledFonts() {
        guard !didRegister else { return }
        didRegister = true

        guard let url = Bundle.main.url(
            forResource: "Montserrat-Variable",
            withExtension: "ttf",
            subdirectory: "Resources/Fonts"
        ) ?? Bundle.main.url(forResource: "Montserrat-Variable", withExtension: "ttf") else {
            assertionFailure("Montserrat-Variable.ttf not found in bundle")
            return
        }

        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            if let error {
                print("FontRegistrar: failed to register Montserrat: \(error.takeUnretainedValue())")
            }
        }
    }
}
