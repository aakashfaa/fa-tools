//
//  ShareSheet.swift
//  FA Tools
//
//  Thin SwiftUI wrapper around UIActivityViewController. Used by
//  ReportPreviewView to hand the exported .docx off to whatever the user
//  picks - Mail, Files, AirDrop, Messages, a third-party app - rather than
//  assuming Mail.app is configured on the device.
//

import SwiftUI

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
