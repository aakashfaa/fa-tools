//
//  CameraCaptureView.swift
//  FA Tools
//
//  Full-screen capture UI: take one or more shots in a single session,
//  review/delete before committing, then hand the batch back to the caller
//  (which writes them to a photo slot). Camera-only - no gallery picker.
//

import SwiftUI

struct CameraCaptureView: View {
    let onFinish: ([UIImage]) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = CameraController()
    @State private var capturedImages: [UIImage] = []
    @State private var isCapturing = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: controller.session)
                .ignoresSafeArea()

            VStack {
                topBar
                Spacer()
                if !capturedImages.isEmpty {
                    thumbnailStrip
                }
                shutterBar
            }
        }
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(.black.opacity(0.5))
                    .clipShape(Circle())
            }
            Spacer()
            if !capturedImages.isEmpty {
                Text("\(capturedImages.count) captured")
                    .font(FATextStyle.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.5))
                    .clipShape(Capsule())
            }
        }
        .padding()
    }

    private var thumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(capturedImages.enumerated()), id: \.offset) { index, image in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Button {
                            capturedImages.remove(at: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .offset(x: 4, y: -4)
                    }
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 76)
    }

    private var shutterBar: some View {
        VStack(spacing: 16) {
            Button {
                isCapturing = true
                controller.capturePhoto { image in
                    isCapturing = false
                    if let image { capturedImages.append(image) }
                }
            } label: {
                Circle()
                    .fill(.white)
                    .frame(width: 72, height: 72)
                    .overlay(
                        Circle()
                            .stroke(.white.opacity(0.6), lineWidth: 4)
                            .frame(width: 84, height: 84)
                    )
                    .opacity(isCapturing ? 0.5 : 1)
            }
            .disabled(isCapturing)

            if !capturedImages.isEmpty {
                Button {
                    onFinish(capturedImages)
                    dismiss()
                } label: {
                    Text("Use \(capturedImages.count) Photo\(capturedImages.count == 1 ? "" : "s")")
                }
                .buttonStyle(FAPrimaryButtonStyle())
                .padding(.horizontal, 32)
            }
        }
        .padding(.bottom, 24)
    }
}
