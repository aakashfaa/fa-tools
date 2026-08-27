//
//  DismissKeyboardOnTap.swift
//  FA Tools
//
//  Tapping anywhere outside the focused field dismisses the keyboard,
//  app-wide - including inside sheets/full-screen covers. A plain SwiftUI
//  `.simultaneousGesture` on one root view can't reach those: a presented
//  sheet is a separate view-controller hierarchy for SwiftUI's own gesture
//  recognition, even though it's still hosted in the same UIWindow. Adding
//  the tap recognizer directly to that UIWindow sidesteps the problem
//  entirely - it sees every touch in the window regardless of which SwiftUI
//  subtree (presenter or presented) the touch actually lands in.
//
//  `cancelsTouchesInView = false` is what makes this "simultaneous": the
//  touch still reaches whatever button/row/etc. is underneath normally, this
//  just also resigns first responder alongside it.
//
//  Dragging the keyboard down to dismiss is unrelated and already covered by
//  `.scrollDismissesKeyboard(.interactively)` on the WindowGroup content in
//  FA_ToolsApp.swift.
//

import UIKit

enum KeyboardDismissInstaller {
    private static var didInstall = false

    @MainActor
    static func installOnKeyWindow() {
        guard !didInstall else { return }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        else { return }

        let tap = UITapGestureRecognizer(target: window, action: #selector(UIView.faa_endEditing))
        tap.cancelsTouchesInView = false
        tap.delegate = SkipActiveFieldDelegate.shared
        window.addGestureRecognizer(tap)
        didInstall = true
    }
}

private extension UIView {
    /// Plain `endEditing(_:)` takes a `Bool`, which doesn't match a gesture
    /// recognizer's expected target-action signature - this no-arg wrapper does.
    @objc func faa_endEditing() {
        endEditing(true)
    }
}

/// A tap that lands inside the field currently being edited (e.g. to move the
/// cursor) must NOT dismiss it - only a tap genuinely outside every text
/// input should. Walks up from the touched view looking for a UITextField/
/// UITextView ancestor; finding one means "let this touch through to the
/// field itself, don't also fire our dismiss action for it."
private final class SkipActiveFieldDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = SkipActiveFieldDelegate()

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UITextField || current is UITextView { return false }
            view = current.superview
        }
        return true
    }
}
