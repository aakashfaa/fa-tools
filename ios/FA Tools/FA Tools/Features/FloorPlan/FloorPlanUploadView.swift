//
//  FloorPlanUploadView.swift
//  FA Tools
//
//  Step 1 of the floor plan flow: pick a PDF or image via the system file
//  picker (no Info.plist entry needed - unlike PhotosUI/camera, fileImporter
//  is a system-owned document picker), choose a page if it's a PDF, rasterize
//  it to a PNG, and hand off to FloorPlanCalibrationView. Uploading a new
//  source for a level that already has one (`existingFloorPlan` non-nil)
//  updates that same row in place (matches the DB's
//  unique(project_id, level_name) constraint) and clears any prior
//  calibration, since a different image invalidates the old alignment.
//

import PDFKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct FloorPlanUploadView: View {
    let project: Project
    let levelName: String
    var existingFloorPlan: ProjectFloorPlan?
    /// Forwarded to FloorPlanCalibrationView so the presenter of *this* view
    /// can unwind the whole upload → calibrate flow at once (this view is one
    /// push deep, calibration is two), instead of leaving the user back on
    /// this now-stale upload screen. When nil, only the calibration screen is
    /// popped.
    var onCalibrated: (() -> Void)?

    @Environment(\.modelContext) private var modelContext

    @State private var isImporterPresented = false
    @State private var pdfDocument: PDFDocument?
    @State private var pdfSourceData: Data?
    @State private var pdfPageThumbnails: [UIImage] = []
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var preparedFloorPlan: ProjectFloorPlan?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if pdfDocument != nil, !pdfPageThumbnails.isEmpty {
                    pdfPagePicker
                } else {
                    importPrompt
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.destructive)
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("\(levelName) Floor Plan")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.pdf, .png, .jpeg],
            onCompletion: handleFileImport
        )
        .overlay {
            if isProcessing {
                ProgressView()
                    .padding(20)
                    .background(FAColor.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .navigationDestination(item: $preparedFloorPlan) { plan in
            FloorPlanCalibrationView(floorPlan: plan, project: project) {
                if let onCalibrated {
                    // Presenter unwinds this view too (popping its children
                    // with it), landing the user back on the floor plan list.
                    onCalibrated()
                } else {
                    preparedFloorPlan = nil
                }
            }
        }
    }

    private var importPrompt: some View {
        FACard {
            VStack(spacing: 12) {
                Image(systemName: "doc.badge.plus")
                    .font(.system(size: 40))
                    .foregroundStyle(FAColor.accentOrange)
                Text("Upload a PDF or image of the \(levelName) floor plan.")
                    .font(FATextStyle.body)
                    .foregroundStyle(FAColor.midGray)
                    .multilineTextAlignment(.center)
                Button("Choose File") {
                    errorMessage = nil
                    isImporterPresented = true
                }
                .buttonStyle(FAPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var pdfPagePicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SELECT PAGE").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 12) {
                ForEach(Array(pdfPageThumbnails.enumerated()), id: \.offset) { index, thumbnail in
                    Button {
                        selectPage(index: index)
                    } label: {
                        VStack(spacing: 6) {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .background(FAColor.nearWhiteFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(FAColor.borderGray, lineWidth: 1)
                                )
                            Text("Page \(index + 1)")
                                .font(FATextStyle.caption)
                                .foregroundStyle(FAColor.midGray)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Button("Choose a Different File") {
                pdfDocument = nil
                pdfSourceData = nil
                pdfPageThumbnails = []
            }
            .buttonStyle(FASecondaryButtonStyle())
        }
    }

    // MARK: - Import

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            importFile(at: url)
        case .failure(let error):
            errorMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    private func importFile(at url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            errorMessage = "Couldn't access the selected file."
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }

        do {
            let data = try Data(contentsOf: url)
            let ext = url.pathExtension.lowercased()
            if ext == "pdf" {
                guard let document = PDFDocument(data: data) else {
                    errorMessage = "That file isn't a readable PDF."
                    return
                }
                guard document.pageCount > 0 else {
                    errorMessage = "That PDF has no pages."
                    return
                }
                pdfSourceData = data
                pdfDocument = document
                pdfPageThumbnails = renderThumbnails(for: document)
            } else {
                guard let image = UIImage(data: data) else {
                    errorMessage = "That file isn't a readable image."
                    return
                }
                finalizeImageSource(image: image)
            }
        } catch {
            errorMessage = "Couldn't read the selected file: \(error.localizedDescription)"
        }
    }

    private func renderThumbnails(for document: PDFDocument) -> [UIImage] {
        var thumbnails: [UIImage] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let aspect = bounds.height / bounds.width
            let thumbnail = page.thumbnail(of: CGSize(width: 200, height: max(1, 200 * aspect)), for: .mediaBox)
            thumbnails.append(thumbnail)
        }
        return thumbnails
    }

    private func selectPage(index: Int) {
        guard let pdfDocument, let page = pdfDocument.page(at: index) else { return }
        isProcessing = true
        defer { isProcessing = false }

        let bounds = page.bounds(for: .mediaBox)
        let renderSize = targetRenderSize(for: bounds.size)
        let rendered = page.thumbnail(of: renderSize, for: .mediaBox)
        finalizePDFSource(pageIndex: index, renderedImage: rendered)
    }

    /// Scales the PDF page's native point size up to a reasonable maximum
    /// pixel dimension so the rasterized plan holds up to on-screen zooming
    /// during calibration and pin placement, without producing an
    /// unreasonably large file.
    private func targetRenderSize(for pageSize: CGSize, maxDimension: CGFloat = 2200) -> CGSize {
        let longest = max(pageSize.width, pageSize.height)
        guard longest > 0 else { return CGSize(width: maxDimension, height: maxDimension) }
        let scale = min(maxDimension / longest, 8) // don't upscale a tiny page absurdly far
        return CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
    }

    // MARK: - Finalize

    private func finalizeImageSource(image: UIImage) {
        do {
            let saved = try FloorPlanStorageService.saveRenderedImage(image)
            createOrUpdateFloorPlan(
                sourceType: .image,
                selectedPage: nil,
                sourceFileName: saved.fileName,
                renderedFileName: saved.fileName,
                pixelSize: saved.pixelSize
            )
        } catch {
            errorMessage = "Couldn't save the image: \(error.localizedDescription)"
        }
    }

    private func finalizePDFSource(pageIndex: Int, renderedImage: UIImage) {
        guard let pdfSourceData else { return }
        do {
            let sourceFileName = try FloorPlanStorageService.saveSourcePDF(data: pdfSourceData)
            let saved = try FloorPlanStorageService.saveRenderedImage(renderedImage)
            createOrUpdateFloorPlan(
                sourceType: .pdf,
                selectedPage: pageIndex + 1,
                sourceFileName: sourceFileName,
                renderedFileName: saved.fileName,
                pixelSize: saved.pixelSize
            )
        } catch {
            errorMessage = "Couldn't save the floor plan: \(error.localizedDescription)"
        }
    }

    private func createOrUpdateFloorPlan(
        sourceType: FloorPlanSourceType,
        selectedPage: Int?,
        sourceFileName: String,
        renderedFileName: String,
        pixelSize: CGSize
    ) {
        let plan: ProjectFloorPlan
        if let existingFloorPlan {
            plan = existingFloorPlan
            if let old = plan.localSourceFileName, old != sourceFileName {
                FloorPlanStorageService.delete(fileName: old)
            }
            if let old = plan.localRenderedImageFileName, old != renderedFileName {
                FloorPlanStorageService.delete(fileName: old)
            }
        } else {
            plan = ProjectFloorPlan(
                project: project,
                levelName: levelName,
                sourceType: sourceType,
                updatedByUserID: AuthService.shared.currentUserID
            )
            modelContext.insert(plan)
        }

        plan.sourceType = sourceType
        plan.selectedPage = selectedPage
        plan.localSourceFileName = sourceFileName
        plan.sourcePath = nil // force re-upload of the new file
        plan.localRenderedImageFileName = renderedFileName
        plan.renderedImagePath = nil // force re-upload
        plan.imageWidthPx = Double(pixelSize.width)
        plan.imageHeightPx = Double(pixelSize.height)
        // A new/replaced source image invalidates any prior calibration.
        plan.centerLat = nil
        plan.centerLng = nil
        plan.metersPerPixel = nil
        plan.rotationDegrees = 0
        plan.calibratedAt = nil
        plan.updatedByUserID = AuthService.shared.currentUserID
        plan.updatedAt = .now
        if plan.syncStatus == .synced { plan.syncStatus = .pending }

        try? modelContext.save()
        SyncService.shared.triggerSync()
        preparedFloorPlan = plan
    }
}
