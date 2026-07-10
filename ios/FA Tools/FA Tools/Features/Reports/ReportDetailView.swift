//
//  ReportDetailView.swift
//  FA Tools
//
//  Hub screen for a single field report: metadata, general notes, line items,
//  open-items import, and the entry point to preview/export. Everything here
//  reads/writes SwiftData directly and works fully offline.
//

import SwiftData
import SwiftUI

struct ReportDetailView: View {
    @Bindable var report: FieldReport

    @Environment(\.modelContext) private var modelContext
    @State private var showingFloorPicker = false
    @State private var showingOpenItemsImport = false
    @State private var showingPreview = false
    @State private var newItemToCapture: FieldReportItem?

    private var hasOpenItemsToReview: Bool {
        !report.openItemsFromPriorVisits.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                metadataCard
                generalNotesCard
                lineItemsSection

                if hasOpenItemsToReview {
                    Button {
                        showingOpenItemsImport = true
                    } label: {
                        Label("Import Open Items from Last Site Visit", systemImage: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(FASecondaryButtonStyle())
                }

                Button {
                    showingPreview = true
                } label: {
                    Label("Preview & Export", systemImage: "doc.richtext")
                }
                .buttonStyle(FAPrimaryButtonStyle())
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Report \(report.displayNumber)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    beginAddItem()
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .confirmationDialog("Which floor?", isPresented: $showingFloorPicker, titleVisibility: .visible) {
            ForEach(report.project?.levels ?? [], id: \.self) { level in
                Button(level) { createItem(levelName: level) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .navigationDestination(item: $newItemToCapture) { item in
            LineItemCaptureView(item: item)
        }
        .sheet(isPresented: $showingOpenItemsImport) {
            OpenItemsImportView(report: report)
        }
        .sheet(isPresented: $showingPreview) {
            ReportPreviewView(report: report)
        }
    }

    private var metadataCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 10) {
                metadataRow("CLIENT", report.project?.clientName ?? "\u{2014}")
                metadataRow("PROJECT", report.project?.name ?? "\u{2014}")
                metadataRow("REPORT BY", report.reporterName)
                metadataRow("DATE", report.reportDate.formatted(date: .abbreviated, time: .omitted))
                metadataRow("TIME", report.startTime.formatted(date: .omitted, time: .shortened))
                metadataRow("WEATHER", report.weatherSummary ?? "Not recorded")
                Divider()
                HStack {
                    Text("COPIES").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                    Spacer()
                    TextField("Owner / Contractor / Architect / File", text: Binding(
                        get: { report.copies ?? "" },
                        set: { report.copies = $0.isEmpty ? nil : $0; touch() }
                    ))
                    .multilineTextAlignment(.trailing)
                    .font(FATextStyle.body)
                }
            }
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            Spacer()
            Text(value).font(FATextStyle.body).foregroundStyle(FAColor.navy)
        }
    }

    private var generalNotesCard: some View {
        FACard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("GENERAL NOTES").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                    Spacer()
                    DictationButton(text: Binding(
                        get: { report.generalNotes ?? "" },
                        set: { report.generalNotes = $0.isEmpty ? nil : $0; touch() }
                    ))
                }
                TextEditor(text: Binding(
                    get: { report.generalNotes ?? "" },
                    set: { report.generalNotes = $0.isEmpty ? nil : $0; touch() }
                ))
                .frame(minHeight: 90)
                .font(FATextStyle.body)
            }
        }
    }

    private var lineItemsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Line Items").font(FATextStyle.sectionTitle).foregroundStyle(FAColor.navy)
            if report.sortedItems.isEmpty {
                Text("No items yet. Tap + to capture your first observation.")
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.midGray)
            } else {
                ForEach(report.sortedItems) { item in
                    NavigationLink(destination: LineItemCaptureView(item: item)) {
                        LineItemRow(item: item, reportDisplayNumber: report.displayNumber)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func beginAddItem() {
        if let levels = report.project?.levels, !levels.isEmpty {
            showingFloorPicker = true
        } else {
            createItem(levelName: nil)
        }
    }

    private func createItem(levelName: String?) {
        let nextSequence = (report.items.map(\.localSequenceNumber).max() ?? 0) + 1
        let item = FieldReportItem(
            report: report,
            localSequenceNumber: nextSequence,
            levelName: levelName,
            sortOrder: report.items.count,
            createdByUserID: AuthService.shared.currentUserID ?? UUID()
        )
        modelContext.insert(item)
        try? modelContext.save()
        newItemToCapture = item
    }

    private func touch() {
        report.updatedAt = .now
        if report.syncStatus == .synced { report.syncStatus = .pending }
        try? modelContext.save()
        SyncService.shared.triggerSync()
    }
}

private struct LineItemRow: View {
    let item: FieldReportItem
    let reportDisplayNumber: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayNumber(reportDisplayNumber: reportDisplayNumber))
                    .font(FATextStyle.caption)
                    .foregroundStyle(FAColor.accentOrange)
                Text(item.title.isEmpty ? "Untitled item" : item.title)
                    .font(FATextStyle.bodyBold)
                    .foregroundStyle(FAColor.navy)
                if let level = item.levelName {
                    Text(level)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
            }
            Spacer()
            Text("\(item.photos.count) photo\(item.photos.count == 1 ? "" : "s")")
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)
        }
        .padding(12)
        .background(FAColor.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(FAColor.borderGray, lineWidth: 1)
        )
    }
}
