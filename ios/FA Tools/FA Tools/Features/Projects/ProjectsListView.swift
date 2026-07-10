//
//  ProjectsListView.swift
//  FA Tools
//

import SwiftData
import SwiftUI

struct ProjectsListView: View {
    @Query(sort: \Project.createdAt, order: .reverse) private var projects: [Project]
    @State private var showingNewProject = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(projects) { project in
                    NavigationLink(destination: ReportsListView(project: project)) {
                        ProjectRow(project: project)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Projects")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNewProject = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            .overlay {
                if projects.isEmpty {
                    ContentUnavailableView(
                        "No Projects Yet",
                        systemImage: "building.2",
                        description: Text("Tap + to set up your first project.")
                    )
                }
            }
            .sheet(isPresented: $showingNewProject) {
                ProjectFormView()
            }
        }
        .tint(FAColor.accentOrange)
    }
}

private struct ProjectRow: View {
    let project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(project.name)
                .font(FATextStyle.cardTitle)
                .foregroundStyle(FAColor.navy)
            HStack(spacing: 8) {
                if let number = project.number, !number.isEmpty {
                    Text("#\(number)")
                }
                if let client = project.clientName, !client.isEmpty {
                    Text("· \(client)")
                }
            }
            .font(FATextStyle.caption)
            .foregroundStyle(FAColor.midGray)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    ProjectsListView()
        .modelContainer(AppModelContainer.make())
}
