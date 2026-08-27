//
//  FloorPlanStatusBadge.swift
//  FA Tools
//
//  Shared status icon/label for a project level's floor plan, extracted out
//  of FloorPlanManagementView so ProjectSettingsView can show the same
//  not-uploaded/needs-alignment/calibrated indicator without duplicating the
//  enum. Defaults to a compact icon-only badge for list rows; pass
//  `showLabel: true` for a labeled variant.
//

import SwiftUI

struct FloorPlanStatusBadge: View {
    enum Status {
        case notUploaded
        case uploadedNotCalibrated
        case calibrated

        var label: String {
            switch self {
            case .notUploaded: return "Not uploaded"
            case .uploadedNotCalibrated: return "Needs GPS alignment"
            case .calibrated: return "Calibrated"
            }
        }

        var color: Color {
            switch self {
            case .notUploaded: return FAColor.midGray
            case .uploadedNotCalibrated: return FAColor.accentOrange
            case .calibrated: return .green
            }
        }

        var systemImage: String {
            switch self {
            case .notUploaded: return "circle.dashed"
            case .uploadedNotCalibrated: return "exclamationmark.triangle.fill"
            case .calibrated: return "checkmark.circle.fill"
            }
        }
    }

    let floorPlan: ProjectFloorPlan?
    var showLabel: Bool = false

    static func status(for floorPlan: ProjectFloorPlan?) -> Status {
        guard let floorPlan else { return .notUploaded }
        return floorPlan.isCalibrated ? .calibrated : .uploadedNotCalibrated
    }

    private var status: Status { Self.status(for: floorPlan) }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.systemImage)
                .foregroundStyle(status.color)
                .imageScale(showLabel ? .medium : .small)
            if showLabel {
                Text(status.label)
                    .font(FATextStyle.caption)
                    .foregroundStyle(status.color)
            }
        }
    }
}
