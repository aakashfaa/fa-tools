//
//  ItemReferenceAuditService.swift
//  FA Tools
//
//  Answers the two questions a reorder now has to ask before it renumbers
//  anything, since a line item's printed "[report#]-NN" is derived from its
//  position (see FieldReportItem.displayNumber):
//
//  1. Does a LATER report explicitly cite this item? Those citations are UUID
//     foreign keys, so they follow the new number automatically - but a PDF or
//     Word file already sent to a client still shows the old one, which is the
//     one genuinely irreversible consequence of reordering.
//  2. Did anybody type the old number into free text by hand? Those are plain
//     strings and nothing updates them on their own.
//
//  Read-only: nothing here mutates the store. ReportDetailView decides what to
//  do with the answers.
//

import Foundation
import SwiftData

@MainActor
enum ItemReferenceAuditService {

    // MARK: - Citing reports

    /// Reports LATER than `item`'s own report that explicitly cite it - either
    /// as a `FieldReportItemReference` ("Import from Previous Report") or as a
    /// carry-forward follow-up item (`carriedFromItemID`). Deduplicated, in
    /// chronological order.
    ///
    /// The implicit "Open Items from Prior Site Visits" mechanism
    /// (`FieldReport.openItemsFromPriorVisits`) is deliberately EXCLUDED: it
    /// auto-pulls every still-`.open` item into every later report in the
    /// project, so counting it would make this warning fire on nearly every
    /// reorder and train people to dismiss it without reading. Only citations
    /// somebody explicitly made count here.
    static func citingReports(for item: FieldReportItem, in context: ModelContext) -> [FieldReport] {
        guard let ownReport = item.report else { return [] }
        let itemID = item.id

        var byID: [UUID: FieldReport] = [:]

        // Same fetch idiom as FieldReportItemReference.originItem(in:) - the
        // link is a bare UUID, not a SwiftData relationship, so it's queried.
        let referenceDescriptor = FetchDescriptor<FieldReportItemReference>(
            predicate: #Predicate { $0.originItemID == itemID }
        )
        for reference in (try? context.fetch(referenceDescriptor)) ?? [] {
            guard let report = reference.report else { continue }
            byID[report.id] = report
        }

        let carriedDescriptor = FetchDescriptor<FieldReportItem>(
            predicate: #Predicate { $0.carriedFromItemID == itemID }
        )
        for carried in (try? context.fetch(carriedDescriptor)) ?? [] {
            guard let report = carried.report else { continue }
            byID[report.id] = report
        }

        return byID.values
            .filter { $0.id != ownReport.id && isLater($0, than: ownReport) }
            .sorted { ($0.reportDate, $0.createdAt) < ($1.reportDate, $1.createdAt) }
    }

    /// Report ordering precedent from ImportPreviousItemsView: date first, then
    /// creation time to break ties between two reports written the same day.
    private static func isLater(_ report: FieldReport, than other: FieldReport) -> Bool {
        (report.reportDate, report.createdAt) > (other.reportDate, other.createdAt)
    }

    // MARK: - Typed-in mentions of an old number

    /// One free-text field somewhere in the project where the old label was
    /// typed by hand. Carries the owning object so the caller can rewrite it.
    struct StaleNumberMention: Identifiable {
        enum Field {
            case reportGeneralNotes(FieldReport)
            case reportCopies(FieldReport)
            case itemTitle(FieldReportItem)
            case itemDescription(FieldReportItem)
            case itemLocationDetail(FieldReportItem)
            case referenceNote(FieldReportItemReference)
        }

        var id: String { "\(fieldKey)|\(oldLabel)" }
        let field: Field
        let oldLabel: String
        /// How many times `oldLabel` appears in that field.
        let occurrences: Int
        /// Human-readable "where", for the confirmation sheet.
        let locationDescription: String
        /// Stable identity of the field itself (independent of which label was
        /// found in it), so a field containing two stale labels is rewritten
        /// once rather than twice.
        let fieldKey: String
    }

    /// Plain substring scan for `oldLabel` (e.g. "F003-05") across every
    /// free-text field in the project a human might have typed a line-item
    /// number into. Substring, not word-boundary: these labels are distinctive
    /// enough that a false positive is far less likely than a missed mention
    /// written as "(F003-05)" or "F003-05,".
    static func staleNumberMentions(oldLabel: String, in project: Project) -> [StaleNumberMention] {
        guard !oldLabel.isEmpty else { return [] }
        var mentions: [StaleNumberMention] = []

        for report in project.reports {
            let reportLabel = "Report \(report.displayNumber)"

            append(
                &mentions,
                text: report.generalNotes,
                oldLabel: oldLabel,
                field: .reportGeneralNotes(report),
                fieldKey: "report:\(report.id):generalNotes",
                where: "\(reportLabel) \u{2014} general notes"
            )
            append(
                &mentions,
                text: report.copies,
                oldLabel: oldLabel,
                field: .reportCopies(report),
                fieldKey: "report:\(report.id):copies",
                where: "\(reportLabel) \u{2014} copies"
            )

            for item in report.sortedItems {
                let itemLabel = "\(reportLabel) \u{2014} \(item.displayNumber(reportDisplayNumber: report.displayNumber))"
                append(
                    &mentions,
                    text: item.title,
                    oldLabel: oldLabel,
                    field: .itemTitle(item),
                    fieldKey: "item:\(item.id):title",
                    where: "\(itemLabel) title"
                )
                append(
                    &mentions,
                    text: item.itemDescription,
                    oldLabel: oldLabel,
                    field: .itemDescription(item),
                    fieldKey: "item:\(item.id):description",
                    where: "\(itemLabel) description"
                )
                append(
                    &mentions,
                    text: item.locationDetail,
                    oldLabel: oldLabel,
                    field: .itemLocationDetail(item),
                    fieldKey: "item:\(item.id):locationDetail",
                    where: "\(itemLabel) location"
                )
            }

            for reference in report.sortedItemReferences {
                append(
                    &mentions,
                    text: reference.note,
                    oldLabel: oldLabel,
                    field: .referenceNote(reference),
                    fieldKey: "reference:\(reference.id):note",
                    where: "\(reportLabel) \u{2014} imported item note"
                )
            }
        }

        return mentions
    }

    private static func append(
        _ mentions: inout [StaleNumberMention],
        text: String?,
        oldLabel: String,
        field: StaleNumberMention.Field,
        fieldKey: String,
        where locationDescription: String
    ) {
        guard let text, !text.isEmpty else { return }
        let occurrences = occurrenceCount(of: oldLabel, in: text)
        guard occurrences > 0 else { return }
        mentions.append(
            StaleNumberMention(
                field: field,
                oldLabel: oldLabel,
                occurrences: occurrences,
                locationDescription: locationDescription,
                fieldKey: fieldKey
            )
        )
    }

    private static func occurrenceCount(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }

    // MARK: - Rewriting

    /// Applies `replacements` (old label -> new label) to every field the given
    /// mentions point at, and marks each owning record dirty so the rewrite
    /// syncs. A field holding two stale labels is rewritten once, with both
    /// substitutions applied in a single pass - see `rewriting(_:with:)`.
    ///
    /// Call only AFTER the reorder itself is committed: the new labels have to
    /// exist before anything is rewritten to them.
    static func applyRewrites(_ mentions: [StaleNumberMention], replacements: [String: String]) {
        var seenFieldKeys = Set<String>()
        for mention in mentions {
            guard seenFieldKeys.insert(mention.fieldKey).inserted else { continue }
            switch mention.field {
            case .reportGeneralNotes(let report):
                report.generalNotes = rewriting(report.generalNotes, with: replacements)
                touch(report)
            case .reportCopies(let report):
                report.copies = rewriting(report.copies, with: replacements)
                touch(report)
            case .itemTitle(let item):
                item.title = rewriting(item.title, with: replacements) ?? item.title
                touch(item)
            case .itemDescription(let item):
                item.itemDescription = rewriting(item.itemDescription, with: replacements)
                touch(item)
            case .itemLocationDetail(let item):
                item.locationDetail = rewriting(item.locationDetail, with: replacements)
                touch(item)
            case .referenceNote(let reference):
                reference.note = rewriting(reference.note, with: replacements)
                touch(reference)
            }
        }
    }

    /// Single left-to-right pass, so substitutions can't cascade: when a reorder
    /// shifts everything down by one, "05 -> 06" followed by "06 -> 07" applied
    /// sequentially would move one mention twice. Text already consumed by a
    /// match is never re-examined.
    private static func rewriting(_ text: String?, with replacements: [String: String]) -> String? {
        guard let text, !text.isEmpty, !replacements.isEmpty else { return text }
        // Longest first, so a label can never be matched by a shorter prefix of
        // another one.
        let keys = replacements.keys.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        var result = ""
        var index = text.startIndex
        outer: while index < text.endIndex {
            for key in keys where text[index...].hasPrefix(key) {
                result += replacements[key] ?? key
                index = text.index(index, offsetBy: key.count)
                continue outer
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    /// Same dirty-marking contract the views use: bump `updatedAt` and send a
    /// `.synced` record back to `.pending` so the next push carries the rewrite.
    /// Saving is the caller's job (one save for the whole batch).
    private static func touch(_ report: FieldReport) {
        report.updatedAt = .now
        if report.syncStatus == .synced { report.syncStatus = .pending }
    }

    private static func touch(_ item: FieldReportItem) {
        item.updatedAt = .now
        if item.syncStatus == .synced { item.syncStatus = .pending }
    }

    /// A reference row has no `updated_at` server-side (see
    /// FieldReportItemReference), so there is nothing to bump - only the status.
    private static func touch(_ reference: FieldReportItemReference) {
        if reference.syncStatus == .synced { reference.syncStatus = .pending }
    }
}
