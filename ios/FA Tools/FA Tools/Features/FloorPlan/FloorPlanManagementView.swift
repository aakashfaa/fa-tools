//
//  FloorPlanManagementView.swift
//  FA Tools
//
//  Entry point for the whole floor plan feature: one row per project level,
//  showing whether it has an uploaded plan and whether that plan is
//  calibrated yet. Tapping a level routes into either the upload flow (no
//  plan yet) or the calibration flow (plan exists - calibrated or not; that
//  screen serves both first-time calibration and re-calibration).
//

import SwiftData
import SwiftUI

struct FloorPlanManagementView: View {
    let project: Project

    @State private var selectedLevel: String?
    @State private var replacingLevel: String?

    private var floorPlansByLevel: [String: ProjectFloorPlan] {
        Dictionary(project.floorPlans.map { ($0.levelName, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        List {
            if !project.levels.isEmpty {
                Section {
                    ForEach(project.levels, id: \.self) { level in
                        Button {
                            selectedLevel = level
                        } label: {
                            FloorPlanLevelRow(level: level, floorPlan: floorPlansByLevel[level])
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if floorPlansByLevel[level] != nil {
                                Button {
                                    replacingLevel = level
                                } label: {
                                    Label("Replace Floor Plan Source", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                        }
                    }
                } footer: {
                    Text("Tap a level to upload a floor plan or adjust its GPS alignment. Touch and hold an uploaded level to replace its source file.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Floor Plans")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if project.levels.isEmpty {
                ContentUnavailableView(
                    "No Floors Defined",
                    systemImage: "square.stack.3d.up.slash",
                    description: Text("Add floors or levels to this project (via Edit Project) before uploading floor plans.")
                )
            }
        }
        .navigationDestination(item: $selectedLevel) { level in
            if let plan = floorPlansByLevel[level] {
                FloorPlanCalibrationView(floorPlan: plan, project: project)
            } else {
                FloorPlanUploadView(project: project, levelName: level)
            }
        }
        .navigationDestination(item: $replacingLevel) { level in
            FloorPlanUploadView(project: project, levelName: level, existingFloorPlan: floorPlansByLevel[level])
        }
    }
}

private struct FloorPlanLevelRow: View {
    let level: String
    let floorPlan: ProjectFloorPlan?

    private enum Status {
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

    private var status: Status {
        guard let floorPlan else { return .notUploaded }
        return floorPlan.isCalibrated ? .calibrated : .uploadedNotCalibrated
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(level)
                    .font(FATextStyle.cardTitle)
                    .foregroundStyle(FAColor.navy)
                Text(status.label)
                    .font(FATextStyle.caption)
                    .foregroundStyle(status.color)
            }
            Spacer()
            Image(systemName: status.systemImage)
                .foregroundStyle(status.color)
        }
        .padding(.vertical, 6)
    }
}
