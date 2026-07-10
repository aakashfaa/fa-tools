//
//  OpenItemsImportView.swift
//  FA Tools
//
//  Items flagged "open" (see LineItemCaptureView's follow-up toggle) surface
//  here on every later report for the same project until resolved. "Still
//  Open" is a no-op - the item keeps its status and will show up again next
//  time. "Resolved" closes the original out and seeds a new full line item
//  in the current report (linked via carriedFromItemID) for documenting the fix.
//

import SwiftData
import SwiftUI

struct OpenItemsImportView: View {
    let report: FieldReport

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var reviewedIDs: Set<UUID> = []

    private var openItems: [FieldReportItem] {
        report.openItemsFromPriorVisits.filter { !reviewedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                if openItems.isEmpty {
                    ContentUnavailableView(
                        "No Open Items",
                        systemImage: "checkmark.circle",
                        description: Text("Nothing carried forward from prior site visits.")
                    )
                } else {
                    ForEach(openItems) { item in
                        OpenItemReviewCard(
                            item: item,
                            onStillOpen: { reviewedIDs.insert(item.id) },
                            onResolved: { resolve(item) }
                        )
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Open Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func resolve(_ original: FieldReportItem) {
        original.status = .resolved
        original.updatedAt = .now
        if original.syncStatus == .synced { original.syncStatus = .pending }

        let nextSequence = (report.items.map(\.localSequenceNumber).max() ?? 0) + 1
        let newItem = FieldReportItem(
            report: report,
            localSequenceNumber: nextSequence,
            levelName: original.levelName,
            title: original.title,
            locationDetail: original.locationDetail,
            itemDescription: original.itemDescription,
            sortOrder: report.items.count,
            carriedFromItemID: original.id,
            createdByUserID: AuthService.shared.currentUserID ?? UUID()
        )
        modelContext.insert(newItem)
        try? modelContext.save()
        SyncService.shared.triggerSync()
        reviewedIDs.insert(original.id)
    }
}

private struct OpenItemReviewCard: View {
    let item: FieldReportItem
    let onStillOpen: () -> Void
    let onResolved: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title.isEmpty ? "Untitled item" : item.title)
                .font(FATextStyle.bodyBold)
                .foregroundStyle(FAColor.navy)
            if let description = item.itemDescription, !description.isEmpty {
                Text(description)
                    .font(FATextStyle.body)
                    .foregroundStyle(FAColor.midGray)
                    .lineLimit(3)
            }
            Text("First noted \(item.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.midGray)

            HStack(spacing: 12) {
                Button("Still Open", action: onStillOpen)
                    .buttonStyle(FASecondaryButtonStyle())
                Button("Resolved / Has Updates", action: onResolved)
                    .buttonStyle(FAPrimaryButtonStyle())
            }
        }
        .padding(.vertical, 6)
    }
}
