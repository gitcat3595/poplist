import SwiftUI

struct TaskRowView: View {
    let task: PopTask
    let doneCount: Int
    let totalCount: Int
    let onCheck: () -> Void

    private var categoryColor: Color {
        switch task.category {
        case .work:     return .blue
        case .home:     return .green
        case .personal: return .purple
        case .other:    return .orange
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onCheck) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.title3)
                    .foregroundStyle(categoryColor)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text(task.text))

            Circle()
                .fill(categoryColor)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 2) {
                Text(task.text)
                    .font(.body)
                    .foregroundStyle(task.isDone ? Color.secondary : Color.primary)
                    .strikethrough(task.isDone)

                HStack(spacing: 8) {
                    Text(task.category.rawValue)
                        .font(.caption)
                        .foregroundStyle(categoryColor)
                    if totalCount > 0 {
                        Text("\(doneCount) / \(totalCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
    }
}
