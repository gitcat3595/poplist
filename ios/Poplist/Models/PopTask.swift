import Foundation
import FirebaseFirestore

enum TaskCategory: String, Codable, CaseIterable {
    case work = "Work"
    case home = "Home"
    case personal = "Personal"
    case other = "Other"

    var sfSymbol: String {
        switch self {
        case .work:     return "briefcase.fill"
        case .home:     return "house.fill"
        case .personal: return "person.fill"
        case .other:    return "tag.fill"
        }
    }
}

enum TaskTiming: String, Codable, CaseIterable {
    case today    = "Today"
    case thisWeek = "This Week"
    case later    = "Later"
}

struct PopTask: Identifiable, Codable {
    @DocumentID var id: String?
    var text: String
    var category: TaskCategory
    var timing: TaskTiming
    var isDone: Bool
    var userId: String
    var createdAt: Date
    /// Child tasks point at the parent document id. Parent tasks stay nil.
    var parentId: String?
    /// Order among siblings, and among parent tasks in the same timing section.
    /// Missing on tasks saved before subtasks existed; those sort as 0.
    var order: Int?

    init(
        id: String? = nil,
        text: String,
        category: TaskCategory,
        timing: TaskTiming,
        isDone: Bool = false,
        userId: String,
        createdAt: Date = .now,
        parentId: String? = nil,
        order: Int = 0
    ) {
        self.id = id
        self.text = text
        self.category = category
        self.timing = timing
        self.isDone = isDone
        self.userId = userId
        self.createdAt = createdAt
        self.parentId = parentId
        self.order = order
    }

    /// Sort index. Older documents with no `order` field count as 0.
    var listOrder: Int { order ?? 0 }

    /// Empty parent ids from older writes are treated as no parent.
    var normalizedParentId: String? {
        guard let parentId, !parentId.isEmpty else { return nil }
        return parentId
    }

    var isParent: Bool { normalizedParentId == nil }
}
