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
