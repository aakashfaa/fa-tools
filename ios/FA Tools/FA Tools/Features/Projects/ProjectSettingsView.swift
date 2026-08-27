//
//  ProjectSettingsView.swift
//  FA Tools
//
//  Unified project settings sheet reachable from the gear icon on the
//  reports list: editable project fields (gated to the project owner),
//  the server-side report-number counter, a link into People with Access
//  (project_members), an editable floors list, and an optional link into the
//  existing floor-plan setup flow.
//
//  Note the report-numbering section is the one part of this screen that is
//  NOT offline-capable: `projects.next_report_number` lives only on the server
//  (see ProjectNumberingService), so it loads live and reports failure rather
//  than showing a stale or blank value.
//

import SwiftData
import SwiftUI

struct ProjectSettingsView: View {
    @Bindable var project: Project

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var canEdit = false

    @State private var nextReportNumber: Int?
    @State private var isLoadingNumber = false
    @State private var numberLoadFailed = false
    @State private var isEditingNumber = false
    @State private var numberDraft = ""
    @State private var isSavingNumber = false
    @State private var numberStatusMessage: String?
    @State private var numberStatusIsError = false

    private var floorPlansByLevel: [String: ProjectFloorPlan] {
        Dictionary(project.floorPlans.map { ($0.levelName, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        Form {
            Section {
                TextField("Project Name", text: nameBinding)
                    .disabled(!canEdit)
                TextField("Project Number", text: numberBinding)
                    .disabled(!canEdit)
                TextField("Client Name", text: clientNameBinding)
                    .disabled(!canEdit)
                TextField("Address", text: locationBinding, axis: .vertical)
                    .disabled(!canEdit)
                if !canEdit {
                    Text("Only the project owner can edit these details")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
            } header: {
                Text("Project")
            }

            Section {
                // Offline-capable, unlike the row below it: the prefix is an
                // ordinary Project field synced by the normal push/pull path,
                // while `next_report_number` only exists on the server.
                HStack {
                    Text("Prefix")
                        .foregroundStyle(FAColor.navy)
                    Spacer()
                    TextField("F", text: prefixBinding)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .disabled(!canEdit)
                }
                startingNumberRow
                if numberLoadFailed {
                    HStack {
                        Text("Needs an internet connection")
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                        Spacer()
                        Button("Retry") {
                            Task { await loadNextReportNumber() }
                        }
                        .font(FATextStyle.caption)
                    }
                }
                if let numberStatusMessage {
                    Text(numberStatusMessage)
                        .font(FATextStyle.caption)
                        .foregroundStyle(numberStatusIsError ? FAColor.destructive : FAColor.navy)
                }
            } header: {
                Text("Report Numbering")
            } footer: {
                Text(numberingFooter)
            }

            Section("People") {
                NavigationLink("People with Access") {
                    ProjectMembersView(project: project)
                }
            }

            Section {
                ForEach(project.levels.indices, id: \.self) { index in
                    HStack {
                        TextField("e.g. Level 3", text: levelBinding(index))
                        if project.levels.indices.contains(index) {
                            FloorPlanStatusBadge(floorPlan: floorPlansByLevel[project.levels[index]])
                        }
                        if project.levels.count > 1 {
                            Button {
                                removeLevel(at: index)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(FAColor.destructive)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button {
                    addLevel()
                } label: {
                    Label("Add Floor / Level", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("Floors / Levels")
            } footer: {
                Text("Used to organize line items during capture.")
            }

            Section {
                NavigationLink {
                    FloorPlanManagementView(project: project)
                } label: {
                    Text("Setup Map (Optional)")
                }
                .buttonStyle(FASecondaryButtonStyle())
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                Text("Only needed if you want GPS-aligned floor plan drawings for this project.")
            }
        }
        .navigationTitle("Project Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear {
            canEdit = project.createdByUserID == AuthService.shared.currentUserID
        }
        .task {
            await loadNextReportNumber()
        }
        .alert("Starting Report Number", isPresented: $isEditingNumber) {
            TextField("1", text: $numberDraft)
                .keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                Task { await saveNextReportNumber() }
            }
        } message: {
            Text("The next report created in this project will use this number. Existing reports keep the numbers they already have.")
        }
    }

    // MARK: - Report numbering

    @ViewBuilder
    private var startingNumberRow: some View {
        if canEdit, nextReportNumber != nil {
            Button {
                numberDraft = nextReportNumber.map(String.init) ?? ""
                numberStatusMessage = nil
                isEditingNumber = true
            } label: {
                HStack {
                    Text("Starting Report Number")
                        .foregroundStyle(FAColor.navy)
                    Spacer()
                    startingNumberValue
                    Image(systemName: "chevron.right")
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.midGray)
                }
            }
            .buttonStyle(.plain)
            .disabled(isSavingNumber)
        } else {
            HStack {
                Text("Starting Report Number")
                    .foregroundStyle(FAColor.navy)
                Spacer()
                startingNumberValue
            }
        }
    }

    @ViewBuilder
    private var startingNumberValue: some View {
        if isLoadingNumber || isSavingNumber {
            ProgressView()
        } else if let nextReportNumber {
            Text("\(nextReportNumber) (\(formattedReportNumber(nextReportNumber)))")
                .font(FATextStyle.body)
                .foregroundStyle(FAColor.midGray)
        } else {
            Text("—")
                .font(FATextStyle.body)
                .foregroundStyle(FAColor.midGray)
        }
    }

    /// Both halves of the section in one sentence, using the project's real
    /// prefix so the example matches what will actually print.
    private var numberingFooter: String {
        let first = formattedReportNumber(nextReportNumber ?? 1)
        let second = formattedReportNumber((nextReportNumber ?? 1) + 1)
        var text = "New reports in this project print as \(first), \(second), etc. Changing the starting number only affects reports created after this point — it won't renumber existing reports. Changing the prefix restyles every report that doesn't have a number typed in by hand."
        if !canEdit {
            text += " Only the project owner can change this."
        }
        return text
    }

    private func formattedReportNumber(_ value: Int) -> String {
        "\(project.reportNumberPrefix)\(String(format: "%03d", value))"
    }

    private func loadNextReportNumber() async {
        isLoadingNumber = true
        numberLoadFailed = false
        defer { isLoadingNumber = false }
        do {
            nextReportNumber = try await ProjectNumberingService.shared.nextReportNumber(projectID: project.id)
        } catch {
            nextReportNumber = nil
            numberLoadFailed = true
        }
    }

    private func saveNextReportNumber() async {
        guard let value = Int(numberDraft.trimmingCharacters(in: .whitespaces)), value > 0 else {
            numberStatusIsError = true
            numberStatusMessage = "Enter a whole number of 1 or higher."
            return
        }
        isSavingNumber = true
        numberStatusMessage = nil
        defer { isSavingNumber = false }
        do {
            try await ProjectNumberingService.shared.setNextReportNumber(value, projectID: project.id)
            nextReportNumber = value
            numberLoadFailed = false
            numberStatusIsError = false
            numberStatusMessage = "Saved — the next report will be \(formattedReportNumber(value))."
        } catch let error as ProjectNumberingService.NumberingError {
            // A rejected value is a user mistake, not a connection problem -
            // saying "check your connection" here would send them looking in
            // entirely the wrong place.
            numberStatusIsError = true
            numberStatusMessage = error.localizedDescription
        } catch {
            numberStatusIsError = true
            numberStatusMessage = "Couldn't save — check your connection."
        }
        await clearNumberStatusMessageShortly()
    }

    /// The app has no toast system, so success/failure shows inline and then
    /// clears itself rather than lingering in the form.
    private func clearNumberStatusMessageShortly() async {
        try? await Task.sleep(for: .seconds(4))
        numberStatusMessage = nil
    }

    // MARK: - Bindings

    private var nameBinding: Binding<String> {
        Binding(
            get: { project.name },
            set: { project.name = $0; touch() }
        )
    }

    private var numberBinding: Binding<String> {
        Binding(
            get: { project.number ?? "" },
            set: { project.number = $0.isEmpty ? nil : $0; touch() }
        )
    }

    private var clientNameBinding: Binding<String> {
        Binding(
            get: { project.clientName ?? "" },
            set: { project.clientName = $0.isEmpty ? nil : $0; touch() }
        )
    }

    private var locationBinding: Binding<String> {
        Binding(
            get: { project.location ?? "" },
            set: { project.location = $0.isEmpty ? nil : $0; touch() }
        )
    }

    /// Deliberately unfussy: any characters are allowed (a prefix is just text
    /// on the server too), only surrounding whitespace is trimmed and the length
    /// is capped so a runaway paste can't wreck the printed header. An empty
    /// prefix is a legitimate choice - numbers then print bare, as "001" - and
    /// the section footer previews whatever is typed either way.
    private var prefixBinding: Binding<String> {
        Binding(
            get: { project.reportNumberPrefix },
            set: {
                project.reportNumberPrefix = String(
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8)
                )
                touch()
            }
        )
    }

    private func levelBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { project.levels.indices.contains(index) ? project.levels[index] : "" },
            set: { newValue in
                guard project.levels.indices.contains(index) else { return }
                project.levels[index] = newValue
                touch()
            }
        )
    }

    // MARK: - Actions

    private func addLevel() {
        project.levels.append("")
        touch()
    }

    private func removeLevel(at index: Int) {
        guard project.levels.indices.contains(index) else { return }
        project.levels.remove(at: index)
        touch()
    }

    private func touch() {
        project.updatedAt = .now
        if project.syncStatus == .synced { project.syncStatus = .pending }
        try? modelContext.save()
        SyncService.shared.triggerSync()
    }
}
