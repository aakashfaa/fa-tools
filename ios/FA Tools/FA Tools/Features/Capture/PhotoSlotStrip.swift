//
//  PhotoSlotStrip.swift
//  FA Tools
//
//  Horizontal thumbnail strip for one photo slot (location or description),
//  supporting multiple photos per slot per the product decision.
//

import SwiftUI

struct PhotoSlotStrip: View {
    let photos: [FieldReportItemPhoto]
    let onAdd: () -> Void
    let onDelete: (FieldReportItemPhoto) -> Void
    var onPlacePin: ((FieldReportItemPhoto) -> Void)? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(photos) { photo in
                    PhotoThumbnail(
                        photo: photo,
                        onDelete: { onDelete(photo) },
                        onPlacePin: onPlacePin.map { callback in { callback(photo) } }
                    )
                }
                Button(action: onAdd) {
                    VStack(spacing: 4) {
                        Image(systemName: "camera.fill")
                        Text("Add").font(FATextStyle.caption)
                    }
                    .foregroundStyle(FAColor.accentOrange)
                    .frame(width: 84, height: 84)
                    .background(FAColor.nearWhiteFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(FAColor.dashedBorderGray, style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct PhotoThumbnail: View {
    let photo: FieldReportItemPhoto
    let onDelete: () -> Void
    var onPlacePin: (() -> Void)? = nil
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(FAColor.lightGrayFill)
                    .overlay(Image(systemName: "photo").foregroundStyle(FAColor.midGray))
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button(action: onDelete) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .offset(x: 6, y: -6)
        }
        .overlay(alignment: .bottomTrailing) {
            if let onPlacePin {
                Button(action: onPlacePin) {
                    Image(systemName: photo.floorX != nil ? "mappin.circle.fill" : "mappin.circle")
                        .foregroundStyle(.white, photo.floorX != nil ? FAColor.accentOrange : Color.black.opacity(0.6))
                }
                .offset(x: 6, y: 6)
            }
        }
        .task {
            if let fileName = photo.localFileName {
                image = UIImage(contentsOfFile: PhotoStorageService.url(for: fileName).path)
            }
        }
    }
}
