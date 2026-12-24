import Foundation
import FirebaseFirestore

@MainActor
final class FirestoreService: ObservableObject {
    @Published var tasks: [PopTask] = []
    @Published private(set) var undoItems: [PopTask] = []

    private let db = Firestore.firestore()
    private var listeners: [ListenerRegistration] = []
    private var openTasks: [PopTask] = []
    private var doneTasks: [PopTask] = []
    private var undoGeneration = 0

    func startListening(userId: String) {
        stopListening()
        openTasks = []
        doneTasks = []
        tasks = []

        // Same composite index as before (userId + isDone + createdAt).
        // Done tasks stay loaded so subtask progress and unchecking still work.
        for isDone in [false, true] {
            let doneFlag = isDone
            let listener = db.collection("tasks")
                .whereField("userId", isEqualTo: userId)
                .whereField("isDone", isEqualTo: doneFlag)
                .order(by: "createdAt", descending: true)
                .addSnapshotListener { [weak self] snapshot, _ in
                    guard let documents = snapshot?.documents else { return }
                    let parsed = documents.compactMap { try? $0.data(as: PopTask.self) }
                    Task { @MainActor in
                        guard let self else { return }
                        if doneFlag {
                            self.doneTasks = parsed
                        } else {
                            self.openTasks = parsed
                        }
                        self.tasks = self.openTasks + self.doneTasks
                    }
                }
            listeners.append(listener)
        }
    }

    func stopListening() {
        listeners.forEach { $0.remove() }
        listeners.removeAll()
    }

    func parents(in timing: TaskTiming) -> [PopTask] {
        tasks
            .filter { $0.isParent && $0.timing == timing && !$0.isDone && $0.id != nil }
            .sorted(by: sortParents)
    }

    func subtasks(of parentId: String) -> [PopTask] {
        tasks
            .filter { $0.normalizedParentId == parentId && $0.id != nil }
            .sorted(by: sortSteps)
    }

    var openParentCount: Int {
        tasks.filter { $0.isParent && !$0.isDone && $0.id != nil }.count
    }

    func addTask(_ task: PopTask) throws {
        try db.collection("tasks").addDocument(from: task)
    }

    func addClassified(_ items: [ClassifiedTask]) async throws {
        let batch = db.batch()
        for item in items {
            var parent = item.task
            parent.parentId = nil
            let parentRef = db.collection("tasks").document()
            parent.id = parentRef.documentID
            try batch.setData(from: parent, forDocument: parentRef)

            let steps = item.subtasks
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for (index, step) in steps.enumerated() {
                let childRef = db.collection("tasks").document()
                let child = PopTask(
                    id: childRef.documentID,
                    text: step,
                    category: parent.category,
                    timing: parent.timing,
                    isDone: false,
                    userId: parent.userId,
                    createdAt: parent.createdAt,
                    parentId: parentRef.documentID,
                    order: index
                )
                try batch.setData(from: child, forDocument: childRef)
            }
        }
        try await batch.commit()
    }

    /// Completes a parent with no remaining steps, or toggles a subtask and
    /// updates the parent. A parent with open subtasks is left unchanged.
    func setDone(_ task: PopTask, isDone: Bool) async throws {
        guard let id = task.id else { return }

        if let parentId = task.normalizedParentId {
            let batch = db.batch()
            batch.updateData(["isDone": isDone], forDocument: db.collection("tasks").document(id))
            let siblingStates = subtasks(of: parentId).map { child -> Bool in
                child.id == id ? isDone : child.isDone
            }
            let parentDone = !siblingStates.isEmpty && siblingStates.allSatisfy { $0 }
            batch.updateData(["isDone": parentDone], forDocument: db.collection("tasks").document(parentId))
            applyLocal(id: id) { $0.isDone = isDone }
            applyLocal(id: parentId) { $0.isDone = parentDone }
            try await batch.commit()
            return
        }

        let children = subtasks(of: id)
        if !children.isEmpty && children.contains(where: { !$0.isDone }) && isDone {
            return
        }
        applyLocal(id: id) { $0.isDone = isDone }
        try await db.collection("tasks").document(id).updateData(["isDone": isDone])
    }

    func deleteTask(_ task: PopTask) async throws {
        guard let id = task.id else { return }
        var snapshot = [task]
        let batch = db.batch()

        if task.isParent {
            let children = subtasks(of: id)
            snapshot.append(contentsOf: children)
            for child in children {
                if let childId = child.id {
                    batch.deleteDocument(db.collection("tasks").document(childId))
                }
            }
        } else if let parentId = task.normalizedParentId,
                  let parent = tasks.first(where: { $0.id == parentId }) {
            snapshot.append(parent)
        }

        if let parentId = task.normalizedParentId {
            let remaining = subtasks(of: parentId).filter { $0.id != id }
            if !remaining.isEmpty {
                let parentDone = remaining.allSatisfy(\.isDone)
                batch.updateData(["isDone": parentDone], forDocument: db.collection("tasks").document(parentId))
                applyLocal(id: parentId) { $0.isDone = parentDone }
            }
        }

        batch.deleteDocument(db.collection("tasks").document(id))
        try await batch.commit()
        removeLocal(ids: Set(snapshot.compactMap(\.id)))
        undoItems = snapshot
        scheduleUndoExpiry()
    }

    func undoDelete() async throws {
        let snapshot = undoItems
        guard !snapshot.isEmpty else { return }
        let batch = db.batch()
        for task in snapshot {
            guard let id = task.id else { continue }
            try batch.setData(from: task, forDocument: db.collection("tasks").document(id))
            if task.isDone {
                doneTasks.removeAll { $0.id == id }
                doneTasks.append(task)
            } else {
                openTasks.removeAll { $0.id == id }
                openTasks.append(task)
            }
        }
        tasks = openTasks + doneTasks
        undoItems = []
        undoGeneration += 1
        try await batch.commit()
    }

    func updateText(_ task: PopTask, text: String) async throws {
        guard let id = task.id else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        applyLocal(id: id) { $0.text = trimmed }
        try await db.collection("tasks").document(id).updateData(["text": trimmed])
    }

    func addSubtask(to parent: PopTask, text: String) async throws {
        guard let parentId = parent.id else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let next = (subtasks(of: parentId).map(\.listOrder).max() ?? -1) + 1
        let childRef = db.collection("tasks").document()
        let child = PopTask(
            id: childRef.documentID,
            text: trimmed,
            category: parent.category,
            timing: parent.timing,
            isDone: false,
            userId: parent.userId,
            parentId: parentId,
            order: next
        )
        let batch = db.batch()
        try batch.setData(from: child, forDocument: childRef)
        if parent.isDone {
            batch.updateData(["isDone": false], forDocument: db.collection("tasks").document(parentId))
            applyLocal(id: parentId) { $0.isDone = false }
        }
        try await batch.commit()
    }

    /// Replaces one step with two. The user supplies both strings; the split
    /// point is not guessed.
    func splitSubtask(_ task: PopTask, first: String, second: String) async throws {
        guard let id = task.id, let parentId = task.normalizedParentId else { return }
        guard let parent = tasks.first(where: { $0.id == parentId }) else { return }
        let leading = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailing = second.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leading.isEmpty, !trailing.isEmpty else { return }

        let siblings = subtasks(of: parentId)
        guard let index = siblings.firstIndex(where: { $0.id == id }) else { return }

        let batch = db.batch()
        batch.updateData(
            ["text": leading, "order": index, "isDone": false],
            forDocument: db.collection("tasks").document(id)
        )

        let newRef = db.collection("tasks").document()
        let created = PopTask(
            id: newRef.documentID,
            text: trailing,
            category: parent.category,
            timing: parent.timing,
            isDone: false,
            userId: parent.userId,
            parentId: parentId,
            order: index + 1
        )
        try batch.setData(from: created, forDocument: newRef)

        for offset in siblings.indices where offset > index {
            guard let siblingId = siblings[offset].id else { continue }
            batch.updateData(["order": offset + 1], forDocument: db.collection("tasks").document(siblingId))
        }
        if parent.isDone {
            batch.updateData(["isDone": false], forDocument: db.collection("tasks").document(parentId))
            applyLocal(id: parentId) { $0.isDone = false }
        }
        try await batch.commit()
    }

    func reorder(_ items: [PopTask]) async throws {
        let batch = db.batch()
        for (index, item) in items.enumerated() {
            guard let id = item.id else { continue }
            applyLocal(id: id) { $0.order = index }
            batch.updateData(["order": index], forDocument: db.collection("tasks").document(id))
        }
        try await batch.commit()
    }

    func updateTask(_ task: PopTask) throws {
        guard let id = task.id else { return }
        try db.collection("tasks").document(id).setData(from: task, merge: true)
    }

    // MARK: - Private

    private func sortParents(_ lhs: PopTask, _ rhs: PopTask) -> Bool {
        if lhs.listOrder != rhs.listOrder { return lhs.listOrder < rhs.listOrder }
        return lhs.createdAt > rhs.createdAt
    }

    private func sortSteps(_ lhs: PopTask, _ rhs: PopTask) -> Bool {
        if lhs.listOrder != rhs.listOrder { return lhs.listOrder < rhs.listOrder }
        return lhs.createdAt < rhs.createdAt
    }

    private func removeLocal(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        openTasks.removeAll { ids.contains($0.id ?? "") }
        doneTasks.removeAll { ids.contains($0.id ?? "") }
        tasks = openTasks + doneTasks
    }

    private func applyLocal(id: String, change: (inout PopTask) -> Void) {
        if let index = openTasks.firstIndex(where: { $0.id == id }) {
            change(&openTasks[index])
        }
        if let index = doneTasks.firstIndex(where: { $0.id == id }) {
            change(&doneTasks[index])
        }
        tasks = openTasks + doneTasks
    }

    private func scheduleUndoExpiry() {
        undoGeneration += 1
        let generation = undoGeneration
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, self.undoGeneration == generation else { return }
            self.undoItems = []
        }
    }
}
