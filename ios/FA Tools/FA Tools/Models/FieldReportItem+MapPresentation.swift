//
//  FieldReportItem+MapPresentation.swift
//  FA Tools
//
//  The single gating decision behind an item's location-related presentation,
//  shared by ReportPreviewView (on-screen) and DocxBodyBuilder (exported .docx)
//  so the two surfaces can never disagree - the same reason
//  FieldReport.openAndReferencedItems lives outside
//  either renderer.
//
//  Floor plans are an optional feature per project, and the location column
//  only means anything for a floor that has one: without a calibrated plan
//  nothing ever auto-generates a location photo (see LocationSnippetRenderer),
//  so the column would print as a permanently empty dashed placeholder. Gating
//  on map *setup* rather than on "does this item happen to have a location
//  photo" is what keeps the layout stable across the items of a mapped floor -
//  including an item whose snippet render failed, which still gets the
//  placeholder because that floor genuinely supports one.
//

import Foundation

extension FieldReportItem {
    /// The calibrated plan for this item's floor, if the project has one.
    /// Uncalibrated plans don't count: they carry no usable geometry, exactly
    /// as in FloorPlanPinPlacementView.
    var calibratedFloorPlan: ProjectFloorPlan? {
        guard let levelName else { return nil }
        return report?.project?.floorPlans.first { $0.levelName == levelName && $0.isCalibrated }
    }

    /// Whether this item's rows keep their location column (location detail on
    /// row 2, location photo cell on row 3) or collapse to full-width
    /// description. One decision for both rows, so they can never disagree.
    ///
    /// `report.includeLocationPhotos` is a hard off-switch: when the user has
    /// turned it off for this report, the whole location column disappears
    /// from preview/export regardless of what's in the slot - that is the
    /// explicit point of the switch, overriding the map-setup/existing-photo
    /// reasoning below.
    ///
    /// Otherwise, map setup is the primary gate, per the header. The
    /// already-has-a-location-photo fallback is not the old "is a photo
    /// present" gate creeping back in - it is the floor: a location photo can
    /// also be added by hand in LineItemCaptureView on any floor, and a photo
    /// the user deliberately took must never be dropped from the printed report
    /// just because the project has no calibrated plan. Collapsing still
    /// happens in the only case it was ever meant to: no map, nothing in the
    /// slot *and* no typed location note, where the cell could only ever be a
    /// dead placeholder. That last term is why `locationDetail` is consulted
    /// here: it prints in this same column (row 2), so a hand-typed "NE
    /// stairwell, level 3" has to keep the column alive on its own even where
    /// the project never set a floor plan up.
    var showsLocationColumn: Bool {
        guard report?.includeLocationPhotos ?? true else { return false }
        if locationDetail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return true
        }
        return calibratedFloorPlan != nil || !photos(in: .location).isEmpty
    }

    /// Suggested description carried over from a previous report, backing the
    /// "insert previous description" pill in LineItemCaptureView. Tried in
    /// order:
    /// 1. `carriedFromItemID` - the explicit carry-forward link. Authoritative
    ///    when present, but empty on essentially all production rows today
    ///    (0 of 51), so it can't be relied on alone.
    /// 2. Otherwise, the most recent non-empty description of an item on the
    ///    same floor (`levelName`) from any *other* report in this project,
    ///    newest report first - resolved through the project's own object
    ///    graph so no ModelContext fetch is needed, mirroring
    ///    `FieldReport.referencedOriginItems`.
    var previousDescriptionSuggestion: String? {
        guard let project = report?.project else { return nil }
        if let carriedFromItemID {
            let itemsByID = Dictionary(
                project.reports.flatMap(\.items).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            if let description = itemsByID[carriedFromItemID]?.itemDescription?
                .trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                return description
            }
        }
        guard let levelName else { return nil }
        let otherReports = project.reports
            .filter { $0.id != report?.id }
            .sorted { ($0.reportDate, $0.createdAt) > ($1.reportDate, $1.createdAt) }
        for otherReport in otherReports {
            for candidate in otherReport.sortedItems where candidate.levelName == levelName {
                if let description = candidate.itemDescription?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                    return description
                }
            }
        }
        return nil
    }
}
