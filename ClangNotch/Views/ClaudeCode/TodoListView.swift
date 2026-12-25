import SwiftUI

struct TodoListView: View {
    let todos: [ClaudeTodoItem]
    var maxItems = 5
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(todos.prefix(expanded ? todos.count : maxItems)) { TodoRow(todo: $0) }
            if todos.count > maxItems {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Text(expanded ? L("접기", "Show less") : L("+\(todos.count - maxItems)개 더", "+\(todos.count - maxItems) more"))
                        .font(.system(size: 11))
                        .foregroundStyle(NotchPalette.ink.opacity(hovering ? 0.8 : 0.5))
                        .padding(.leading, 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
            }
        }
    }
}

/// 할 일 카드: what is left to do, with the finished ones folded into one line.
struct TodoCard: View {
    let project: String?
    let todos: [ClaudeTodoItem]
    @State private var showsAll = false

    var body: some View {
        let left = todos.filter { $0.status != .completed }
        let done = todos.count - left.count
        VStack(alignment: .leading, spacing: 8) {
            if !left.isEmpty || showsAll {
                if !left.isEmpty {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NotchPalette.ink.opacity(0.5))
                        .lineLimit(1)
                }
                TodoListView(todos: showsAll ? todos : left, maxItems: showsAll ? todos.count : 4)
            }
            if done > 0 { doneLine(done, titled: left.isEmpty) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchTile(cornerRadius: 18)
    }

    private var title: String {
        project.map { L("\($0) 할 일", "\($0) TASKS") } ?? L("할 일", "CURRENT TASKS")
    }

    private func doneLine(_ done: Int, titled: Bool) -> some View {
        let count = L("\(done)개 완료", "\(done) done")
        return Button {
            withAnimation(.smooth(duration: 0.25)) { showsAll.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(NotchPalette.done)
                    .frame(width: 14)
                Text(titled ? "\(title) · \(count)" : count)
                    .foregroundStyle(NotchPalette.ink.opacity(titled ? 0.86 : 0.58))
                Spacer(minLength: 8)
                Text(showsAll ? L("접기", "Show less") : L("완료 항목 보기", "Show finished"))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .fixedSize()
                Image(systemName: showsAll ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
            }
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct TodoRow: View {
    let todo: ClaudeTodoItem

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .frame(width: 14)
            Text(todo.content)
                .font(.system(size: 11.5, weight: todo.status == .inProgress ? .semibold : .regular))
                .foregroundStyle(NotchPalette.ink.opacity(todo.status == .inProgress ? 1 : todo.status == .pending ? 0.7 : 0.45))
                .strikethrough(todo.status == .completed)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var symbol: String {
        switch todo.status {
        case .pending: "circle"
        case .inProgress: "circle.lefthalf.filled"
        case .completed: "checkmark.circle.fill"
        }
    }

    private var tint: Color {
        switch todo.status {
        case .pending: NotchPalette.ink.opacity(0.4)
        case .inProgress: NotchPalette.ink
        case .completed: NotchPalette.done
        }
    }
}
