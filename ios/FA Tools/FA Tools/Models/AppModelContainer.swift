//
//  AppModelContainer.swift
//  FA Tools
//

import Foundation
import SwiftData

enum AppModelContainer {
    static func make() -> ModelContainer {
        let schema = Schema([
            Project.self,
            FieldReport.self,
            FieldReportItem.self,
            FieldReportItemPhoto.self,
            FieldReportItemReference.self,
            ProjectFloorPlan.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Failed to create SwiftData ModelContainer: \(error)")
        }
    }
}
