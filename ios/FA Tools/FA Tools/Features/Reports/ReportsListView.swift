//
//  ReportsListView.swift
//  FA Tools
//
//  Tapping "+" immediately creates a report with prefilled date/time/weather/
//  reporter and drops the user straight into capture - no form to fill in
//  first. Works fully offline; report_number stays provisional until synced.
//

import SwiftData
import SwiftUI

struct ReportsListView: View {
    let project: Project

    @Environment(\.modelContext) private var modelContext
    @State private var isCreating = false
    @State private var createdReport: FieldReport?
    @State private var showingSettings = false

    private var sortedReports: [FieldReport] {
        project.reports.sorted { ($0.reportDate, $0.createdAt) > ($1.reportDate, $1.createdAt) }
    }

    /// Deleted underneath this screen - e.g. a sync pass removing a project
    /// this account lost access to, or a report/item deleted on another
    /// device, while it was open. Reading properties of a deleted SwiftData
    /// model can trap, so nothing touches `project` once this is true (same
    /// guard as LineItemCaptureView.isGone).
    private var isGone: Bool {
        project.isDeleted || project.modelContext == nil
    }

    var body: some View {
        if isGone {
            Color.clear
        } else {
            content
        }
    }

    private var content: some View {
        List {
            ForEach(sortedReports) { report in
                NavigationLink(destination: ReportDetailView(report: report)) {
                    ReportRow(report: report)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await createReport() }
                } label: {
                    if isCreating {
                        ProgressView()
                    } else {
                        Image(systemName: "plus.circle.fill")
                    }
                }
                .disabled(isCreating)
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                ProjectSettingsView(project: project)
            }
        }
        .overlay {
            if sortedReports.isEmpty {
                ContentUnavailableView(
                    "No Field Reports",
                    systemImage: "doc.text",
                    description: Text("Tap + to start a new site visit report.")
                )
            }
        }
        .navigationDestination(item: $createdReport) { report in
            ReportDetailView(report: report)
        }
    }

    private func createReport() async {
        isCreating = true
        defer { isCreating = false }

        LocationWeatherService.shared.requestLocation()
        try? await Task.sleep(nanoseconds: 800_000_000)
        let weather = await LocationWeatherService.shared.fetchWeatherSummary()

        // Draft ordinal, not a report number: only the still-unnumbered reports
        // count towards it, so it stays 1, 2, 3... and resets as they pick up
        // their real server-assigned numbers. Counting *every* report (including
        // synced, numbered ones) is what used to produce "DRAFT-3, DRAFT-4,
        // DRAFT-5..." - a running count that looked exactly like the project
        // numbering it was standing in for.
        let nextSequence = (project.reports
            .filter { $0.reportNumber == nil }
            .map(\.localSequenceNumber)
            .max() ?? 0) + 1
        let report = FieldReport(
            project: project,
            localSequenceNumber: nextSequence,
            reporterUserID: AuthService.shared.currentUserID ?? UUID(),
            reporterName: AuthService.shared.currentUserFullName ?? "",
            weatherSummary: weather
        )
        modelContext.insert(report)
        try? modelContext.save()
        SyncService.shared.triggerSync()
        createdReport = report
    }
}

private struct ReportRow: View {
    let report: FieldReport

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Report \(report.displayNumber)")
                    .font(FATextStyle.cardTitle)
                    .foregroundStyle(FAColor.navy)
                if report.reportNumber == nil {
                    Text("DRAFT")
                        .font(FATextStyle.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(FAColor.lightGrayFill)
                        .clipShape(Capsule())
                }
            }
            Text(report.reportDate.formatted(date: .abbreviated, time: .omitted))
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)
        }
        .padding(.vertical, 4)
    }
}
