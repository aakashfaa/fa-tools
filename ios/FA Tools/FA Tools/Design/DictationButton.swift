//
//  DictationButton.swift
//  FA Tools
//
//  Reusable mic button: tap to start on-device dictation, tap again to stop
//  and append the transcript to the bound text. Used for general notes and
//  for line item title/description during capture.
//

import SwiftUI

struct DictationButton: View {
    @Binding var text: String

    private let speech = SpeechRecognitionService.shared
    @State private var isRecording = false
    @State private var baseText = ""
    @State private var permissionDenied = false

    var body: some View {
        Button {
            Task { await toggle() }
        } label: {
            Image(systemName: isRecording ? "waveform" : "mic.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(isRecording ? FAColor.destructive : FAColor.accentOrange)
                .clipShape(Circle())
        }
        .alert("Microphone Access Needed", isPresented: $permissionDenied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Enable microphone and speech recognition access in Settings to dictate notes.")
        }
    }

    private func toggle() async {
        if isRecording {
            let finalText = speech.stop()
            text = baseText.isEmpty ? finalText : "\(baseText) \(finalText)"
            isRecording = false
        } else {
            guard await speech.requestAuthorization() else {
                permissionDenied = true
                return
            }
            baseText = text
            do {
                try speech.start()
                isRecording = true
            } catch {
                print("DictationButton: failed to start recording: \(error)")
            }
        }
    }
}
