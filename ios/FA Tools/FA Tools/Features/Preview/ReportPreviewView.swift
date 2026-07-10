//
//  ReportPreviewView.swift
//  FA Tools
//
//  Mobile-adapted approximation of the branded template for on-device review
//  before export. The pixel-exact deliverable is the generated .docx
//  (DocxTemplateBuilder) - this screen just needs to evoke the same
//  structure/branding so the user can sanity-check content before sending.
//

import SwiftUI

struct ReportPreviewView: View {
    let report: FieldReport

    @Environment(\.dismiss) private var dismiss
    @State private var isExporting = false
    @State private var exportedFileURL: URL?
    @State private var showingMailCompose = false
    @State private var exportError: String?

    @State private var isPreparingSendSheet = false
    @State private var generatedDocxData: Data?
    @State private var showingSendEmailSheet = false
    @State private var sendSheetError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    divider
                    metadataGrid
                    if let notes = report.generalNotes, !notes.isEmpty {
                        generalNotesSection(notes)
                    }
                    divider
                    ForEach(Array(report.sortedItems.enumerated()), id: \.element.id) { _, item in
                        LineItemPreviewBlock(item: item, reportDisplayNumber: report.displayNumber)
                    }
                    if !report.openItemsFromPriorVisits.isEmpty {
                        divider
                        openItemsSection
                    }
                }
                .padding(.bottom, 24)
            }
            .background(Color.white)
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let exportError {
                        Text(exportError)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                    }
                    if let sendSheetError {
                        Text(sendSheetError)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                    }
                    Button {
                        Task { await exportAndSend() }
                    } label: {
                        if isExporting {
                            ProgressView().tint(.white)
                        } else {
                            Label("Export & Email to Myself", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(FAPrimaryButtonStyle())
                    .disabled(isExporting || isPreparingSendSheet)

                    Button {
                        Task { await prepareAndShowSendSheet() }
                    } label: {
                        if isPreparingSendSheet {
                            ProgressView()
                        } else {
                            Label("Send to Recipients", systemImage: "paperplane")
                        }
                    }
                    .buttonStyle(FASecondaryButtonStyle())
                    .disabled(isExporting || isPreparingSendSheet)
                }
                .padding()
                .background(.ultraThinMaterial)
            }
            .sheet(isPresented: $showingMailCompose) {
                if let exportedFileURL {
                    MailComposeView(
                        fileURL: exportedFileURL,
                        subject: "Field Report \(report.displayNumber) - \(report.project?.name ?? "")",
                        recipient: AuthService.shared.currentUserEmail
                    )
                }
            }
            .sheet(isPresented: $showingSendEmailSheet) {
                if let generatedDocxData {
                    SendEmailSheet(
                        docxData: generatedDocxData,
                        fileName: "Field Report \(report.displayNumber).docx",
                        defaultSubject: "Field Report \(report.displayNumber) - \(report.project?.name ?? "")"
                    )
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("FIELD REPORT")
                .font(FAFont.montserrat(26, .extrabold))
                .foregroundStyle(FAColor.navy)
            Text("Construction Observation Report")
                .font(FAFont.montserrat(13, .regular))
                .foregroundStyle(FAColor.midGray)
            Text(report.displayNumber)
                .font(FAFont.arial(22, bold: true))
                .foregroundStyle(FAColor.accentOrange)
                .padding(.top, 4)
        }
        .padding(16)
    }

    private var divider: some View {
        Rectangle().fill(FAColor.accentOrange).frame(height: 8)
    }

    private var metadataGrid: some View {
        VStack(spacing: 0) {
            metadataRow("CLIENT", report.project?.clientName ?? "\u{2014}", "PROJECT NO.", report.project?.number ?? "\u{2014}")
            metadataRow("PROJECT", report.project?.name ?? "\u{2014}", "REPORT BY", report.reporterName)
            metadataRow("REPORT NO.", report.displayNumber, "DATE", report.reportDate.formatted(date: .abbreviated, time: .omitted))
            metadataRow("TIME", report.startTime.formatted(date: .omitted, time: .shortened), "WEATHER", report.weatherSummary ?? "\u{2014}")
            if let copies = report.copies, !copies.isEmpty {
                metadataFullRow("COPIES", copies)
            }
        }
        .background(FAColor.white)
    }

    private func metadataRow(_ label1: String, _ value1: String, _ label2: String, _ value2: String) -> some View {
        HStack(spacing: 0) {
            metadataCell(label1, value1)
            metadataCell(label2, value2)
        }
        Divider()
    }

    private func metadataCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(FAFont.montserrat(10, .semibold)).foregroundStyle(FAColor.midGray)
            Text(value).font(FAFont.montserrat(13, .regular)).foregroundStyle(FAColor.navy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metadataFullRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(FAFont.montserrat(10, .semibold)).foregroundStyle(FAColor.midGray)
            Text(value).font(FAFont.montserrat(13, .regular)).foregroundStyle(FAColor.navy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func generalNotesSection(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("GENERAL NOTES")
                .font(FAFont.arial(11, bold: true))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(FAColor.navy)
            Text(notes)
                .font(FAFont.arial(13))
                .foregroundStyle(FAColor.navy)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var openItemsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Open Items from Prior Site Visits")
                .font(FAFont.montserrat(15, .bold))
                .foregroundStyle(FAColor.navy)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            VStack(spacing: 0) {
                HStack {
                    Text("Item").font(FAFont.arial(11, bold: true)).foregroundStyle(.white)
                    Spacer()
                }
                .padding(8)
                .background(FAColor.navy)

                ForEach(report.openItemsFromPriorVisits) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.displayNumber(reportDisplayNumber: originReportDisplayNumber(for: item)))
                            Text(item.createdAt.formatted(date: .numeric, time: .omitted))
                        }
                        .font(FAFont.arial(11))
                        .foregroundStyle(FAColor.midGray)
                        .frame(width: 90, alignment: .leading)

                        Text(item.itemDescription ?? item.title)
                            .font(FAFont.arial(12))
                            .foregroundStyle(FAColor.navy)
                    }
                    .padding(10)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func originReportDisplayNumber(for item: FieldReportItem) -> String {
        item.report?.displayNumber ?? "\u{2014}"
    }

    private func exportAndSend() async {
        isExporting = true
        exportError = nil
        defer { isExporting = false }
        do {
            let data = try await DocxTemplateBuilder.build(report: report)
            let fileName = "Field Report \(report.displayNumber).docx"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try data.write(to: url, options: .atomic)
            exportedFileURL = url
            showingMailCompose = true
        } catch {
            exportError = "Couldn't generate the report: \(error.localizedDescription)"
        }
    }

    private func prepareAndShowSendSheet() async {
        isPreparingSendSheet = true
        sendSheetError = nil
        defer { isPreparingSendSheet = false }
        do {
            generatedDocxData = try await DocxTemplateBuilder.build(report: report)
            showingSendEmailSheet = true
        } catch {
            sendSheetError = "Couldn't generate the report: \(error.localizedDescription)"
        }
    }
}

private struct LineItemPreviewBlock: View {
    let item: FieldReportItem
    let reportDisplayNumber: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("ITEM")
                    .font(FAFont.arial(11, bold: true))
                    .foregroundStyle(.white)
                    .padding(8)
                    .frame(width: 70)
                    .background(FAColor.accentOrange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayNumber(reportDisplayNumber: reportDisplayNumber))
                        .font(FAFont.arial(13, bold: true))
                    if !item.title.isEmpty {
                        Text(item.title).font(FAFont.arial(13, bold: true))
                    }
                }
                .foregroundStyle(FAColor.navy)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FAColor.lightGrayFill)
            }

            HStack(alignment: .top, spacing: 0) {
                Text(item.locationDetail ?? "\u{2014}")
                    .font(FAFont.arial(10, bold: true))
                    .foregroundStyle(FAColor.midGray)
                    .padding(8)
                    .frame(width: 140, alignment: .leading)
                Text(item.itemDescription ?? "\u{2014}")
                    .font(FAFont.arial(12))
                    .foregroundStyle(FAColor.navy)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(Divider(), alignment: .bottom)

            HStack(alignment: .top, spacing: 8) {
                photoGrid(for: .location).frame(width: 140)
                photoGrid(for: .description).frame(maxWidth: .infinity)
            }
            .padding(8)
            .background(FAColor.nearWhiteFill)
        }
        .overlay(RoundedRectangle(cornerRadius: 0).stroke(FAColor.borderGray, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func photoGrid(for slot: PhotoSlot) -> some View {
        let photos = item.photos(in: slot)
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
            ForEach(photos) { photo in
                PreviewThumbnail(photo: photo)
            }
        }
        .frame(minHeight: photos.isEmpty ? 60 : nil)
        .overlay {
            if photos.isEmpty {
                Text(slot == .location ? "Insert site photo" : "Insert site photo / detail photo")
                    .font(FAFont.arial(9))
                    .foregroundStyle(FAColor.midGray)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

private struct PreviewThumbnail: View {
    let photo: FieldReportItemPhoto
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(FAColor.lightGrayFill)
            }
        }
        .frame(height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .task {
            if let fileName = photo.localFileName {
                image = UIImage(contentsOfFile: PhotoStorageService.url(for: fileName).path)
            }
        }
    }
}
