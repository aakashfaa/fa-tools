//
//  ImportPreviousItemsView.swift
//  FA Tools
//
//  "Import from Previous Report" flow wired to a report detail section's "+"
//  menu action. Two steps: pick a past report in the same project, then
//  multi-select its items to cite into the current report as
//  FieldReportItemReference rows. Cited items always render inside this
//  report's "Unclosed Items" section regardless of which section's "+" menu
//  was used to invoke this flow - references have no floor of their own by
//  design (see FieldReport.referencedOriginItems / FieldReportItemReference).
//
//  This view owns its own NavigationStack; present it in a plain .sheet, not
//  wrapped in another NavigationStack.
//

import SwiftData
import SwiftUI

struct ImportPreviousItemsView: View {
    let report: FieldReport

    @Environment(\.dismiss) private var dismiss

    private var otherReports: [FieldReport] {
        (report.project?.reports ?? [])
            .filter { $0.id != report.id }
            .sorted { ($0.reportDate, $0.createdAt) > ($1.reportDate, $1.createdAt) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if otherReports.isEmpty {
                    ContentUnavailableView(
                        "No Other Reports Yet",
                        systemImage: "doc.on.doc",
                        description: Text("Items can be imported once this project has more than one report.")
                    )
                } else {
                    List(otherReports) { otherReport in
                        NavigationLink {
                            ImportItemsFromReportView(
                                originReport: otherReport,
                                report: report,
                                onImported: { dismiss() }
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Report \(otherReport.displayNumber)")
                                    .font(FATextStyle.bodyBold)
                                    .foregroundStyle(FAColor.navy)
                                Text(otherReport.reportDate.formatted(date: .abbreviated, time: .omitted))
                                    .font(FATextStyle.caption)
                                    .foregroundStyle(FAColor.midGray)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Import Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// Falls back to a truncated snippet of the description when there's no title,
/// and only drops to "No description yet" when both are empty - "Untitled item"
/// read as broken/missing data to testers even when the item had real content.
private func displayTitle(title: String, description: String?) -> String {
    guard title.isEmpty else { return title }
    guard let description, !description.isEmpty else { return "No description yet" }
    let snippetLimit = 50
    if description.count > snippetLimit {
        return String(description.prefix(snippetLimit)) + "\u{2026}"
    }
    return description
}

/// Step 2: multi-select items from `originReport` to cite into `report`.
/// `onImported` dismisses the *whole* ImportPreviousItemsView sheet (not just
/// this pushed screen) - it's the closure form of hoisting dismiss up to the
/// top-level NavigationStack owner, since this view's own @Environment(\.dismiss)
/// would only pop back to step 1.
private struct ImportItemsFromReportView: View {
    let originReport: FieldReport
    let report: FieldReport
    let onImported: () -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var selectedItemIDs: Set<UUID> = []

    private var alreadyImportedIDs: Set<UUID> {
        Set(report.itemReferences.map(\.originItemID))
    }

    var body: some View {
        List(originReport.sortedItems, id: \.id) { item in
            row(for: item)
        }
        .listStyle(.plain)
        .navigationTitle("Report \(originReport.displayNumber)")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            importButton
        }
    }

    @ViewBuilder
    private func row(for item: FieldReportItem) -> some View {
        let alreadyImported = alreadyImportedIDs.contains(item.id)
        let isSelected = selectedItemIDs.contains(item.id)

        Button {
            guard !alreadyImported else { return }
            if isSelected {
                selectedItemIDs.remove(item.id)
            } else {
                selectedItemIDs.insert(item.id)
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.displayNumber(reportDisplayNumber: originReport.displayNumber))
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.accentOrange)
                    Text(displayTitle(title: item.title, description: item.itemDescription))
                        .font(FATextStyle.bodyBold)
                        .foregroundStyle(FAColor.navy)
                    if let description = item.itemDescription, !description.isEmpty {
                        Text(description)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.midGray)
                            .lineLimit(2)
                    }
                    if alreadyImported {
                        Text("Already imported")
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.midGray)
                            .italic()
                    }
                }
                Spacer()
                if alreadyImported {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(FAColor.midGray)
                } else if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(FAColor.accentOrange)
                } else {
                    Image(systemName: "circle")
                        .foregroundStyle(FAColor.borderGray)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(alreadyImported)
        .opacity(alreadyImported ? 0.5 : 1)
    }

    private var importButton: some View {
        Button {
            importSelected()
        } label: {
            Text("Import \(selectedItemIDs.count) Item\(selectedItemIDs.count == 1 ? "" : "s")")
        }
        .buttonStyle(FAPrimaryButtonStyle())
        .padding()
        .disabled(selectedItemIDs.isEmpty)
        .background(FAColor.white)
    }

    /// Creates one FieldReportItemReference per selection and dismisses the
    /// entire import sheet - never mutates the origin items themselves.
    private func importSelected() {
        let ordered = originReport.sortedItems.filter { selectedItemIDs.contains($0.id) }
        var nextOrder = (report.itemReferences.map(\.sortOrder).max() ?? -1) + 1
        for item in ordered {
            let reference = FieldReportItemReference(
                report: report,
                originItemID: item.id,
                sortOrder: nextOrder,
                createdByUserID: AuthService.shared.currentUserID ?? UUID()
            )
            modelContext.insert(reference)
            nextOrder += 1
        }
        try? modelContext.save()
        SyncService.shared.triggerSync()
        onImported()
    }
}
