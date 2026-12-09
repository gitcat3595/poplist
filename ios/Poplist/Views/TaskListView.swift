import SwiftUI

struct TaskListView: View {
    @EnvironmentObject private var authVM: AuthViewModel
    @EnvironmentObject private var proStore: ProStore
    @StateObject private var store = FirestoreService()
    @StateObject private var voice = VoiceService()
    @State private var showVoiceInput = false
    @State private var showSettings = false
    @State private var showChildrenRemaining = false

    var body: some View {
        NavigationStack {
            Group {
                if store.openParentCount == 0 {
                    emptyState
                } else {
                    taskList
                }
            }
            .navigationTitle("Poplist")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    EditButton()
                    Button { showSettings = true } label: {
                        Image(systemName: "person.circle")
                    }
                    .accessibilityLabel(Text(String(localized: "settings_title")))
                    Button { showVoiceInput = true } label: {
                        Image(systemName: "mic.fill")
                    }
                    .accessibilityLabel(Text(String(localized: "tap_to_speak")))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !store.undoItems.isEmpty {
                    UndoBanner {
                        Task { try? await store.undoDelete() }
                    }
                }
            }
        }
        .sheet(isPresented: $showVoiceInput) {
            VoiceInputView(onCommit: addTasks)
                .environmentObject(voice)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(authVM)
                .environmentObject(proStore)
        }
        .alert(String(localized: "children_remaining"), isPresented: $showChildrenRemaining) {
            Button(String(localized: "ok"), role: .cancel) {}
        }
        .onAppear {
            if let uid = authVM.user?.uid {
                store.startListening(userId: uid)
            }
        }
        .onDisappear {
            store.stopListening()
        }
    }

    // MARK: - List

    private var sections: [TaskSection] {
        TaskTiming.allCases.compactMap { timing in
            let parents = store.parents(in: timing)
            return parents.isEmpty ? nil : TaskSection(timing: timing, parents: parents)
        }
    }

    private var taskList: some View {
        List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.parents) { task in
                        NavigationLink {
                            TaskDetailView(parentId: task.id ?? "", store: store)
                        } label: {
                            row(for: task)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                Task { try? await store.deleteTask(task) }
                            } label: {
                                Label(String(localized: "delete"), systemImage: "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        var moved = section.parents
                        moved.move(fromOffsets: source, toOffset: destination)
                        Task { try? await store.reorder(moved) }
                    }
                } header: {
                    Text(timingTitle(section.timing))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func row(for task: PopTask) -> some View {
        let children = task.id.map { store.subtasks(of: $0) } ?? []
        let doneCount = children.filter(\.isDone).count
        return TaskRowView(
            task: task,
            doneCount: doneCount,
            totalCount: children.count,
            onCheck: {
                if !children.isEmpty && doneCount < children.count {
                    showChildrenRemaining = true
                } else {
                    Task { try? await store.setDone(task, isDone: true) }
                }
            }
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "mic")
                .font(.title)
                .foregroundStyle(.secondary)
            Text(String(localized: "empty_title"))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32)
    }

    private func timingTitle(_ timing: TaskTiming) -> String {
        switch timing {
        case .today:    return String(localized: "timing_today")
        case .thisWeek: return String(localized: "timing_this_week")
        case .later:    return String(localized: "timing_later")
        }
    }

    // MARK: - Actions

    private func addTasks(_ items: [ClassifiedTask]) async {
        guard let uid = authVM.user?.uid else { return }
        var counts: [TaskTiming: Int] = [:]
        for item in items {
            counts[item.task.timing, default: 0] += 1
        }
        var cursor: [TaskTiming: Int] = [:]
        for timing in TaskTiming.allCases {
            let minOrder = store.parents(in: timing).map(\.listOrder).min() ?? 0
            cursor[timing] = minOrder - (counts[timing] ?? 0)
        }

        var prepared: [ClassifiedTask] = []
        for item in items {
            var copy = item
            let timing = copy.task.timing
            copy.task.order = cursor[timing] ?? 0
            cursor[timing, default: 0] += 1
            copy.task.userId = uid
            copy.task.parentId = nil
            prepared.append(copy)
        }
        try? await store.addClassified(prepared)
    }
}

struct UndoBanner: View {
    let onUndo: () -> Void

    var body: some View {
        HStack {
            Text(String(localized: "deleted_task"))
            Spacer()
            Button(String(localized: "undo"), action: onUndo)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.thinMaterial)
    }
}

private struct TaskSection: Identifiable {
    let timing: TaskTiming
    let parents: [PopTask]
    var id: TaskTiming { timing }
}

struct TaskDetailView: View {
    let parentId: String
    @ObservedObject var store: FirestoreService
    @Environment(\.dismiss) private var dismiss

    @State private var draftName = ""
    @State private var didLoadName = false
    @State private var newStep = ""
    @State private var editingChildId: String?
    @State private var editingText = ""
    @State private var splitTargetId: String?
    @State private var splitFirst = ""
    @State private var splitSecond = ""
    @State private var editMode: EditMode = .inactive

    private var parent: PopTask? {
        store.tasks.first { $0.id == parentId }
    }

    private var children: [PopTask] {
        store.subtasks(of: parentId)
    }

    private var taskIDs: String {
        store.tasks.compactMap(\.id).sorted().joined(separator: ",")
    }

    var body: some View {
        List {
            Section {
                TextField(String(localized: "task_name"), text: $draftName)
                    .font(.body)
                    .onSubmit(saveName)
            }

            Section(String(localized: "subtasks_header")) {
                ForEach(children) { child in
                    childRow(child)
                }
                .onMove(perform: moveChildren)

                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .foregroundStyle(.secondary)
                    TextField(String(localized: "add_step"), text: $newStep)
                        .onSubmit(addStep)
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .navigationTitle(String(localized: "break_down"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !store.undoItems.isEmpty {
                UndoBanner {
                    Task { try? await store.undoDelete() }
                }
            }
        }
        .onAppear {
            guard parent != nil else {
                dismiss()
                return
            }
            loadNameIfNeeded()
        }
        .onDisappear {
            saveName()
            if let editingChildId, let child = children.first(where: { $0.id == editingChildId }) {
                commitEdit(child)
            }
        }
        .onChange(of: taskIDs) { _ in
            if parent == nil { dismiss() }
        }
        .sheet(isPresented: splitSheetPresented) {
            splitSheet
        }
    }

    private var splitSheetPresented: Binding<Bool> {
        Binding(
            get: { splitTargetId != nil },
            set: { if !$0 { splitTargetId = nil } }
        )
    }

    private var splitSheet: some View {
        NavigationStack {
            List {
                TextField(String(localized: "split_first"), text: $splitFirst)
                TextField(String(localized: "split_second"), text: $splitSecond)
            }
            .navigationTitle(String(localized: "split"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "cancel")) { splitTargetId = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "done")) { commitSplit() }
                        .disabled(
                            splitFirst.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            splitSecond.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func childRow(_ child: PopTask) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { try? await store.setDone(child, isDone: !child.isDone) }
            } label: {
                Image(systemName: child.isDone ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.title3)
                    .foregroundStyle(child.isDone ? Color.secondary : Color.primary)
            }
            .buttonStyle(.borderless)

            if editingChildId == child.id {
                TextField(String(localized: "step_placeholder"), text: $editingText)
                    .onSubmit { commitEdit(child) }
            } else {
                Text(child.text)
                    .font(.body)
                    .foregroundStyle(child.isDone ? Color.secondary : Color.primary)
                    .strikethrough(child.isDone)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { beginEdit(child) }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(String(localized: "split")) { beginSplit(child) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                Task { try? await store.deleteTask(child) }
            } label: {
                Label(String(localized: "delete"), systemImage: "trash")
            }
        }
        .contextMenu {
            Button(String(localized: "split")) { beginSplit(child) }
            Button(String(localized: "delete"), role: .destructive) {
                Task { try? await store.deleteTask(child) }
            }
        }
    }

    private func loadNameIfNeeded() {
        guard !didLoadName, let parent else { return }
        draftName = parent.text
        didLoadName = true
    }

    private func saveName() {
        guard let parent else { return }
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != parent.text else { return }
        Task { try? await store.updateText(parent, text: trimmed) }
    }

    private func addStep() {
        guard let parent else { return }
        let trimmed = newStep.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newStep = ""
        Task { try? await store.addSubtask(to: parent, text: trimmed) }
    }

    private func beginEdit(_ child: PopTask) {
        if let currentId = editingChildId, currentId != child.id,
           let current = children.first(where: { $0.id == currentId }) {
            commitEdit(current)
        }
        editingChildId = child.id
        editingText = child.text
    }

    private func commitEdit(_ child: PopTask) {
        let trimmed = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
        editingChildId = nil
        guard !trimmed.isEmpty, trimmed != child.text else { return }
        Task { try? await store.updateText(child, text: trimmed) }
    }

    private func beginSplit(_ child: PopTask) {
        splitTargetId = child.id
        splitFirst = child.text
        splitSecond = ""
    }

    private func commitSplit() {
        guard let splitTargetId,
              let child = children.first(where: { $0.id == splitTargetId }) else { return }
        let first = splitFirst
        let second = splitSecond
        self.splitTargetId = nil
        Task { try? await store.splitSubtask(child, first: first, second: second) }
    }

    private func moveChildren(from source: IndexSet, to destination: Int) {
        var items = children
        items.move(fromOffsets: source, toOffset: destination)
        Task { try? await store.reorder(items) }
    }
}
