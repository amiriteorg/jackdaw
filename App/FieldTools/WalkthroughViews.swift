import JackdawKit
import SwiftUI

/// The walkthroughs: guided lists of rooms or shots for a move-in, a rental car, a claim.
struct WalkthroughsView: View {
    @Binding var path: [FieldToolsDestination]
    @Environment(AppModel.self) private var model
    @State private var starting = false
    @State private var confirmDelete: Walkthrough?
    private var store: WalkthroughStore { WalkthroughStore.shared }

    var body: some View {
        let open = store.walkthroughs.filter { $0.finishedAt == nil }.sorted { $0.createdAt > $1.createdAt }
        let done = store.walkthroughs.filter { $0.finishedAt != nil }.sorted { $0.createdAt > $1.createdAt }
        List {
            Group {
                if let problem = store.problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.attention)
                }
                Section {
                    Button { starting = true } label: { Label("Start a walkthrough", systemImage: "plus") }
                } footer: {
                    Text("Move-in, move-out, a rental car, a claim or a sale: a list of places to capture, filed in one folder. Tap a step to open the camera for it.")
                }
                if !open.isEmpty {
                    Section("In progress") { ForEach(open) { row($0) } }
                }
                if !done.isEmpty {
                    Section("Finished") { ForEach(done) { row($0) } }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .navigationTitle("Walkthroughs")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.loadIfNeeded() }
        .sheet(isPresented: $starting) {
            StartWalkthroughView { id in path.append(.walkthrough(id)) }
        }
        .confirmationDialog(
            "Delete this walkthrough?",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible,
            presenting: confirmDelete
        ) { walkthrough in
            Button("Delete walkthrough", role: .destructive) { store.delete(walkthrough.id) }
        } message: { walkthrough in
            Text("Only the checklist and its notes go. The captures stay in the library, in “\(walkthrough.folder)”.")
        }
    }

    private func row(_ walkthrough: Walkthrough) -> some View {
        let progress = walkthrough.progress(captures: model.captureCounts(walkthrough))
        return NavigationLink(value: FieldToolsDestination.walkthrough(walkthrough.id)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(walkthrough.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.primary)
                Text("\(walkthrough.folder) · \(walkthrough.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Text("\(progress.done) of \(progress.total) steps")
                    .font(Theme.mono(.caption)).foregroundStyle(progress.isComplete ? Theme.primary : Theme.secondary)
            }
            .padding(.vertical, 2)
        }
        .swipeActions {
            Button("Delete", role: .destructive) { confirmDelete = walkthrough }
        }
    }
}

// MARK: - Start

/// Choose a template (or a blank list), a name, the folder, and for a move-out the move-in
/// to compare with.
struct StartWalkthroughView: View {
    let onStart: (UUID) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: WalkthroughTemplate.Kind? = .moveIn
    @State private var name = WalkthroughTemplate.named(.moveIn).name
    @State private var useExisting = false
    @State private var newFolder = ""
    @State private var existingFolder = ""
    @State private var comparesTo: UUID?
    private var store: WalkthroughStore { WalkthroughStore.shared }

    private var template: WalkthroughTemplate? { kind.map(WalkthroughTemplate.named) }
    /// Earlier walkthroughs a new one of this kind can compare with, newest first.
    private var candidates: [Walkthrough] {
        guard let wanted = template?.comparesWith else { return [] }
        return store.walkthroughs.filter { $0.template == wanted }.sorted { $0.createdAt > $1.createdAt }
    }
    private var folder: String {
        (useExisting ? existingFolder : newFolder).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section("Checklist") {
                        ForEach(WalkthroughTemplate.all) { template in
                            choice(template.name, summary: template.summary, selected: kind == template.kind) { choose(template.kind) }
                        }
                        choice("Custom", summary: "Your own list: add the steps as you go.", selected: kind == nil) { choose(nil) }
                    }
                    Section("Name") {
                        TextField("Name", text: $name)
                            .accessibilityLabel("Walkthrough name")
                    }
                    Section {
                        if !model.folders.isEmpty {
                            Picker("Folder", selection: $useExisting) {
                                Text("New folder").tag(false)
                                Text("Existing folder").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        if useExisting {
                            Picker("Folder", selection: $existingFolder) {
                                ForEach(model.folders, id: \.self) { Text($0).tag($0) }
                            }
                        } else {
                            TextField("Folder name", text: $newFolder)
                                .accessibilityLabel("New folder name")
                        }
                    } header: {
                        Text("Folder")
                    } footer: {
                        Text("Captures for every step are filed here, titled with the step. Folder names stay in the library; they are not signed into the captures.")
                    }
                    if !candidates.isEmpty {
                        Section {
                            Picker("Compare with", selection: $comparesTo) {
                                Text("Nothing").tag(UUID?.none)
                                ForEach(candidates) { earlier in
                                    Text("\(earlier.name), \(earlier.createdAt.formatted(date: .abbreviated, time: .omitted))").tag(Optional(earlier.id))
                                }
                            }
                        } footer: {
                            Text("Each step lists what was captured for the same room then.")
                        }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle("Start a walkthrough")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") { start() }
                        .disabled(folder.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                store.loadIfNeeded()
                existingFolder = model.folders.first ?? ""
                choose(kind)
            }
        }
    }

    private func choice(_ title: String, summary: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Theme.primary)
                    Text(summary).font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Theme.eye).accessibilityHidden(true) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ kind: WalkthroughTemplate.Kind?) {
        self.kind = kind
        let base = kind.map { WalkthroughTemplate.named($0).name } ?? "Walkthrough"
        name = base
        let date = Date().formatted(.dateTime.day().month(.abbreviated).year())
        newFolder = Walkthrough.uniqueFolderName("\(base) \(date)", existing: model.folders)
        comparesTo = candidates.first?.id
    }

    private func start() {
        var walkthrough = template.map { Walkthrough(template: $0, name: name, folder: folder) }
            ?? Walkthrough(name: name, folder: folder, steps: [])
        walkthrough.name = name.trimmingCharacters(in: .whitespaces)
        walkthrough.comparesTo = comparesTo
        store.add(walkthrough)
        dismiss()
        onStart(walkthrough.id)
    }
}

// MARK: - A walkthrough

struct WalkthroughDetailView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @State private var editMode: EditMode = .inactive
    @State private var newStep = ""
    @State private var detail: StepRef?
    @State private var showSummary = false
    private var store: WalkthroughStore { WalkthroughStore.shared }

    struct StepRef: Identifiable { var id: UUID }

    var body: some View {
        if let walkthrough = store.walkthrough(id) {
            content(walkthrough)
        } else {
            ContentUnavailableView("Walkthrough not found", systemImage: "checklist")
                .onAppear { store.loadIfNeeded() }
        }
    }

    private func content(_ walkthrough: Walkthrough) -> some View {
        let counts = model.captureCounts(walkthrough)
        let progress = walkthrough.progress(captures: counts)
        let earlier = walkthrough.comparesTo.flatMap(store.walkthrough)
        return List {
            Group {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(progress.done) of \(progress.total) steps")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.primary)
                            Spacer()
                            let total = counts.values.reduce(0, +)
                            Text(total == 1 ? "1 capture" : "\(total) captures").font(Theme.mono(.caption)).foregroundStyle(Theme.secondary)
                        }
                        ProgressView(value: progress.fraction)
                            .tint(Theme.eye)
                            .accessibilityLabel("Progress")
                            .accessibilityValue("\(progress.done) of \(progress.total) steps captured")
                        Label(walkthrough.folder, systemImage: "folder").font(.caption).foregroundStyle(Theme.secondary)
                        if let earlier {
                            Label("Compared with \(earlier.name), \(earlier.createdAt.formatted(date: .abbreviated, time: .omitted))",
                                  systemImage: "arrow.left.arrow.right")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    ForEach(walkthrough.steps) { step in
                        StepRow(step: step, count: counts[step.id] ?? 0,
                                earlier: earlier.flatMap { Walkthrough.matchingStep(for: step, in: $0) }.map { model.captures(for: $0.id).count },
                                onCapture: { capture(step, in: walkthrough) },
                                onDetails: { detail = StepRef(id: step.id) })
                    }
                    .onMove { offsets, destination in store.update(id) { $0.moveSteps(fromOffsets: offsets, toOffset: destination) } }
                    .onDelete { offsets in store.update(id) { $0.removeSteps(at: offsets) } }
                    HStack {
                        TextField("Add a step, e.g. Kitchen: oven, sink", text: $newStep)
                            .submitLabel(.done)
                            .onSubmit(addStep)
                            .accessibilityLabel("New step")
                        Button("Add", action: addStep)
                            .disabled(newStep.trimmingCharacters(in: .whitespaces).isEmpty)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                } header: {
                    Text("Steps")
                } footer: {
                    Text("Tap a step to open the camera for it. Its captures go into “\(walkthrough.folder)”, titled with the step. A step is done once it has a capture.")
                }
                Section {
                    if walkthrough.finishedAt == nil {
                        Button("Finish walkthrough") {
                            store.update(id) { $0.finishedAt = Date() }
                            showSummary = true
                        }
                        .buttonStyle(PillButtonStyle())
                    } else {
                        Button("Show summary") { showSummary = true }
                            .buttonStyle(PillButtonStyle())
                        Button("Continue walkthrough") { store.update(id) { $0.finishedAt = nil } }
                            .buttonStyle(PillButtonStyle(prominent: false))
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .environment(\.editMode, $editMode)
        .navigationTitle(walkthrough.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // An explicit toggle, as in the library: a toolbar EditButton reads the
                // navigation stack's edit mode, not this list's.
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
                .fontWeight(editMode.isEditing ? .semibold : .regular)
            }
        }
        .sheet(item: $detail) { ref in
            StepDetailView(walkthroughID: id, stepID: ref.id) { step in
                detail = nil
                capture(step, in: walkthrough)
            }
        }
        .sheet(isPresented: $showSummary) { WalkthroughSummaryView(id: id) }
    }

    private func addStep() {
        let text = newStep
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        store.update(id) { walkthrough in
            let parsed = Walkthrough.Step(parsing: text)
            walkthrough.addStep(parsed.title, shots: parsed.shots)
        }
        newStep = ""
    }

    /// Opens the camera for `step`: the capture screen closes the library when it sees the
    /// target, and files what is captured under the walkthrough's folder with the step's name.
    private func capture(_ step: Walkthrough.Step, in walkthrough: Walkthrough) {
        FieldTools.shared.captureTarget = CaptureTarget(walkthrough: walkthrough.id, step: step.id,
                                                        folder: walkthrough.folder, title: step.captureTitle)
    }
}

private struct StepRow: View {
    let step: Walkthrough.Step
    let count: Int
    /// Captures of the matching step in the walkthrough this compares with; nil without one.
    let earlier: Int?
    let onCapture: () -> Void
    let onDetails: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onCapture) {
                HStack(spacing: 10) {
                    Image(systemName: count > 0 ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(count > 0 ? Theme.eye : Theme.tertiary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.primary)
                        if !step.shots.isEmpty {
                            Text(step.shots).font(.caption).foregroundStyle(Theme.secondary)
                        }
                        if !step.notes.isEmpty {
                            Text(step.notes).font(.caption).foregroundStyle(Theme.tertiary).lineLimit(2)
                        }
                        Text(caption).font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "camera").foregroundStyle(Theme.secondary).accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(step.title)
            .accessibilityValue(accessibilityValue)
            .accessibilityHint("Opens the camera for this step")
            Button(action: onDetails) {
                Image(systemName: "info.circle").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Notes and captures for \(step.title)")
        }
    }

    private var caption: String {
        var parts = [count == 0 ? "No capture yet" : count == 1 ? "1 capture" : "\(count) captures"]
        if let earlier { parts.append("\(earlier) before") }
        return parts.joined(separator: " · ")
    }

    private var accessibilityValue: String {
        ([count > 0 ? "Done" : "Not captured yet", caption] + (step.notes.isEmpty ? [] : ["Note: \(step.notes)"])).joined(separator: ", ")
    }
}

// MARK: - A step

/// A step's notes, its captures, and what was captured for the same room in the walkthrough
/// this one compares with.
struct StepDetailView: View {
    let walkthroughID: UUID
    let stepID: UUID
    let onCapture: (Walkthrough.Step) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var notes = ""
    @State private var title = ""
    @State private var shots = ""
    private var store: WalkthroughStore { WalkthroughStore.shared }

    var body: some View {
        NavigationStack {
            if let walkthrough = store.walkthrough(walkthroughID), let step = walkthrough.steps.first(where: { $0.id == stepID }) {
                let earlierWalkthrough = walkthrough.comparesTo.flatMap(store.walkthrough)
                let earlierStep = earlierWalkthrough.flatMap { Walkthrough.matchingStep(for: step, in: $0) }
                Form {
                    Group {
                        Section("Step") {
                            TextField("Place", text: $title).accessibilityLabel("Step name")
                            TextField("What to capture", text: $shots, axis: .vertical).accessibilityLabel("What to capture")
                        }
                        Section {
                            TextField("Anything to note: a scuff that was already there, a meter reading", text: $notes, axis: .vertical)
                                .lineLimit(3...8)
                                .accessibilityLabel("Notes")
                        } header: {
                            Text("Notes")
                        } footer: {
                            Text("Kept with the walkthrough on this iPhone; not signed.")
                        }
                        Section {
                            Button { save(); onCapture(stepWithEdits(step)) } label: { Label("Capture this step", systemImage: "camera") }
                                .buttonStyle(PillButtonStyle())
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        captureSection("Captures", items: model.captures(for: step.id), empty: "Nothing captured for this step yet.")
                        if let earlierWalkthrough {
                            if let earlierStep {
                                captureSection("\(earlierWalkthrough.name): \(earlierStep.title)", items: model.captures(for: earlierStep.id),
                                               empty: "Nothing was captured for this step then.")
                            } else {
                                Section(earlierWalkthrough.name) {
                                    Text("No step with this name in \(earlierWalkthrough.name).").font(.footnote).foregroundStyle(Theme.secondary)
                                }
                            }
                        }
                    }
                    .listRowBackground(Theme.surface)
                }
                .scrollContentBackground(.hidden)
                .background(Theme.ground)
                .navigationTitle(step.title)
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: UUID.self) { EvidenceDetailView(id: $0) }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() } }
                }
                .onAppear {
                    notes = step.notes
                    title = step.title
                    shots = step.shots
                }
            } else {
                ContentUnavailableView("Step not found", systemImage: "checklist")
            }
        }
    }

    private func stepWithEdits(_ step: Walkthrough.Step) -> Walkthrough.Step {
        var edited = step
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { edited.title = name }
        return edited
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        store.update(walkthroughID) { walkthrough in
            guard let index = walkthrough.steps.firstIndex(where: { $0.id == stepID }) else { return }
            walkthrough.steps[index].notes = notes
            walkthrough.steps[index].shots = shots.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { walkthrough.steps[index].title = name }
        }
    }

    private func captureSection(_ title: String, items: [EvidenceItem], empty: String) -> some View {
        Section(title) {
            if items.isEmpty {
                Text(empty).font(.footnote).foregroundStyle(Theme.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            NavigationLink(value: item.id) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Thumbnail(item: item)
                                        .frame(width: 88, height: 88)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    Text(item.createdAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                                }
                            }
                            .accessibilityLabel("\(item.kind.rawValue), \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

// MARK: - Summary

struct WalkthroughSummaryView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private var store: WalkthroughStore { WalkthroughStore.shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let walkthrough = store.walkthrough(id) {
                    let captures = walkthrough.steps.flatMap { step in
                        model.captures(for: step.id).map { Walkthrough.Capture(step: step.id, at: $0.createdAt) }
                    }
                    let summary = walkthrough.summary(of: captures)
                    VStack(spacing: 14) {
                        Card {
                            HStack {
                                Eyebrow(walkthrough.name)
                                Spacer()
                                Eyebrow(walkthrough.finishedAt.map { "finished \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "in progress")
                            }
                            FactTable(rows: rows(summary, folder: walkthrough.folder), monoValues: true)
                        }
                        if !summary.missing.isEmpty {
                            Card {
                                Eyebrow("Not captured")
                                Text(summary.missing.joined(separator: "\n"))
                                    .font(.subheadline).foregroundStyle(Theme.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Text("The captures are in the library, in “\(walkthrough.folder)”. Export that folder to hand them over, signed.")
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    .padding(16)
                }
            }
            .background(Theme.ground)
            .navigationTitle("Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func rows(_ summary: Walkthrough.Summary, folder: String) -> [(String, String)] {
        var rows = [
            ("Steps covered", "\(summary.stepsCovered) of \(summary.stepsTotal)"),
            ("Captures", "\(summary.captures)")
        ]
        if let first = summary.first, let last = summary.last {
            rows.append(("First", first.formatted(date: .abbreviated, time: .shortened)))
            rows.append(("Last", last.formatted(date: .abbreviated, time: .shortened)))
            rows.append(("Time span", CaptureScreen.clock(summary.span ?? 0)))
        }
        rows.append(("Folder", folder))
        return rows
    }
}
