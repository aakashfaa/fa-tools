//
//  ProjectFormView.swift
//  FA Tools
//
//  Project setup happens once, before any site visits. Created locally and
//  instantly usable offline; SyncService pushes it up when connectivity allows.
//

import SwiftData
import SwiftUI

struct ProjectFormView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var number = ""
    @State private var clientName = ""
    @State private var location = ""
    @State private var levels: [String] = [""]

    var body: some View {
        NavigationStack {
            Form {
                Section("Project") {
                    TextField("Project Name", text: $name)
                    TextField("Project Number", text: $number)
                    TextField("Client Name", text: $clientName)
                    TextField("Address", text: $location, axis: .vertical)
                }

                Section {
                    ForEach(levels.indices, id: \.self) { index in
                        HStack {
                            TextField("e.g. Level 3", text: $levels[index])
                            if levels.count > 1 {
                                Button {
                                    levels.remove(at: index)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(FAColor.destructive)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Button {
                        levels.append("")
                    } label: {
                        Label("Add Floor / Level", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Floors / Levels")
                } footer: {
                    Text("Used to organize line items during capture. Leave blank if this project has no floors to track separately.")
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        let cleanLevels = levels
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let project = Project(
            name: name.trimmingCharacters(in: .whitespaces),
            number: number.isEmpty ? nil : number,
            clientName: clientName.isEmpty ? nil : clientName,
            location: location.isEmpty ? nil : location,
            levels: cleanLevels,
            createdByUserID: AuthService.shared.currentUserID
        )
        modelContext.insert(project)
        try? modelContext.save()
        SyncService.shared.triggerSync()
        dismiss()
    }
}

#Preview {
    ProjectFormView()
        .modelContainer(AppModelContainer.make())
}
