import SwiftUI

/// 세션 화면's body: the conversation, and 답장 under it where a message can go in.
struct SessionConversationView: View {
    /// As `DoneNotice.source` writes it.
    let key: String
    let isActive: Bool
    let failure: TurnFailure?
    @StateObject private var conversation = SessionConversation()
    @ObservedObject private var replies = SessionReplies.shared
    @State private var unfolded: Set<String> = []
    @State private var atEnd = true
    @State private var height: CGFloat = 0
    private static let end = "end"

    var body: some View {
        VStack(spacing: 10) {
            talk
            if replies.ready.contains(key) { reply }
        }
        .task(id: key) { await conversation.follow(key) }
        .task(id: key) {
            while !Task.isCancelled {
                await replies.check(key)
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onDisappear { if replies.open == key { replies.close() } }
    }

    private var talk: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 9) {
                    let rows = ConversationRow.rows(conversation.items)
                    if conversation.before != nil {
                        Button {
                            let top = rows.first?.id
                            Task {
                                await conversation.readOlder()
                                if let top { proxy.scrollTo(top, anchor: .top) }
                            }
                        } label: {
                            Text(L("이전 대화 보기", "Show earlier"))
                                .font(.system(size: 11))
                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(rows) { row in view(row).id(row.id) }
                    if conversation.isLoaded { ending(rows) }
                    Color.clear.frame(height: 0).id(Self.end)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.end)).maxY } action: { atEnd = $0 <= height + 40 }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .coordinateSpace(name: Self.end)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onChange(of: conversation.items) { old, _ in
                // An unfolded file stays where it was pressed; only news moves the end.
                guard old.isEmpty || atEnd else { return }
                DispatchQueue.main.async { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if !conversation.isLoaded { ProgressView().controlSize(.small) } }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .notchTile(cornerRadius: 14)
    }

    @ViewBuilder
    private func ending(_ rows: [ConversationRow]) -> some View {
        if isActive {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L("작업 중", "Working"))
            }
            .font(.system(size: 11))
            .foregroundColor(NotchPalette.ink.opacity(0.5))
        } else if let failure {
            Label(L("오류로 멈춤, \(failure.text)", "Stopped: \(failure.text)"), systemImage: "exclamationmark.octagon.fill")
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.danger)
        } else if rows.isEmpty {
            Text(L("대화 없음", "No conversation yet"))
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
        } else if let turn = ConversationRow.lastTurn(conversation.items) {
            TimelineView(.everyMinute) { _ in
                Text(L("\(AgentFigures.ago(turn.ended)), \(Self.length(turn.took)) 걸림", "\(AgentFigures.ago(turn.ended)), took \(Self.length(turn.took))"))
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.ink.opacity(0.4))
            }
        }
    }

    private static func length(_ time: TimeInterval) -> String {
        let seconds = max(1, Int(time)), minutes = seconds / 60
        if minutes == 0 { return L("\(seconds)초", "\(seconds)s") }
        if minutes < 60 { return L("\(minutes)분 \(seconds % 60)초", "\(minutes)m \(seconds % 60)s") }
        return L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m")
    }

    @ViewBuilder
    private func view(_ row: ConversationRow) -> some View {
        switch row.content {
        case .prompt(let item): prompt(item)
        case .answer(let item): NotchMarkdown(text: item.text)
        case .question(let item): question(item)
        case .tools(let tools): run(tools, id: row.id)
        case .change(let change): file(change, id: row.id)
        }
    }

    private func prompt(_ item: MobileTranscriptItem) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if !item.text.isEmpty {
                Text(item.text)
                    .font(.system(size: 12))
                    .foregroundColor(NotchPalette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(NotchPalette.ink.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if let count = item.images?.count, count > 0 {
                Label(L("사진 \(count)장", "Photos: \(count)"), systemImage: "photo")
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 60)
    }

    private func question(_ item: MobileTranscriptItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array((item.options ?? []).enumerated()), id: \.offset) { _, option in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("•")
                    Text(option.label).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11.5))
                .foregroundColor(NotchPalette.ink.opacity(0.7))
            }
        }
    }

    private func toggle(_ id: String) {
        withAnimation(.easeOut(duration: 0.18)) {
            if unfolded.remove(id) == nil { unfolded.insert(id) }
        }
    }

    @ViewBuilder
    private func run(_ tools: [MobileTranscriptItem], id: String) -> some View {
        let only = tools.count == 1 ? tools[0] : nil
        let folds = only == nil || only?.command != nil
        let open = folds && unfolded.contains(id)
        VStack(alignment: .leading, spacing: 5) {
            Button { if folds { toggle(id) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "terminal").font(.system(size: 10)).frame(width: 14)
                    if let only {
                        Text(only.text).fontWeight(.medium)
                        Text(only.detail ?? "").truncationMode(.middle)
                    } else {
                        Text(L("도구 \(tools.count)개", "\(tools.count) tools")).fontWeight(.medium)
                        Text(ConversationRow.names(tools))
                    }
                    if folds { chevron(open: open) }
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(tools) { tool in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if only == nil { Text(tool.text).fontWeight(.medium) }
                        Text(tool.command ?? tool.detail ?? "")
                            .font(.system(size: 10.5, design: .monospaced))
                            .lineLimit(8)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 20)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundColor(NotchPalette.ink.opacity(0.5))
    }

    private func chevron(open: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 8, weight: .semibold))
            .rotationEffect(.degrees(open ? 180 : 0))
            .foregroundColor(NotchPalette.ink.opacity(0.4))
            .accessibilityHidden(true)
    }

    private func file(_ change: MobileFileChange, id: String) -> some View {
        let open = unfolded.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button { toggle(id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    Text(URL(fileURLWithPath: change.path).lastPathComponent)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if change.addedLines > 0 { Text("+\(change.addedLines)").foregroundColor(NotchPalette.done) }
                    if change.removedLines > 0 { Text("−\(change.removedLines)").foregroundColor(NotchPalette.danger) }
                    chevron(open: open)
                }
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(change.path)
            if open {
                ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in diff(line) }
                    .textSelection(.enabled)
                Color.clear.frame(height: 6)
            }
        }
        .background(NotchPalette.ink.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func diff(_ line: String) -> some View {
        if line.hasPrefix("@@") {
            Rectangle().fill(NotchPalette.ink.opacity(0.12)).frame(height: 1).padding(.vertical, 4)
        } else {
            let tint: Color? = line.hasPrefix("+") ? NotchPalette.done : line.hasPrefix("-") ? NotchPalette.danger : nil
            Text(line.isEmpty ? " " : line)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(NotchPalette.ink.opacity(tint == nil ? 0.55 : 0.92))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 1.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint?.opacity(0.14) ?? .clear)
        }
    }

    @ViewBuilder
    private var reply: some View {
        if replies.open == key {
            ReplyField(key: key, onSent: {})
        } else {
            let draft = replies.drafts[key] ?? ""
            Button { replies.start(key) } label: {
                Text(draft.isEmpty ? L("답장", "Reply") : draft)
                    .font(.system(size: 12.5))
                    .foregroundColor(NotchPalette.ink.opacity(draft.isEmpty ? 0.4 : 1))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 34)
                    .notchPiece(RoundedRectangle(cornerRadius: 11, style: .continuous), fill: NotchPalette.ink.opacity(0.08))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct NotchMarkdown: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(MarkdownBlock.blocks(text).enumerated()), id: \.offset) { _, block in view(block) }
        }
        .font(.system(size: 12))
        .lineSpacing(3)
        .foregroundColor(NotchPalette.ink.opacity(0.9))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .line(let text, let indent):
            Self.inline(text).fixedSize(horizontal: false, vertical: true).padding(.leading, CGFloat(indent) * 12)
        case .bullet(let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                Self.inline(text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 12)
        case .heading(let text):
            Self.inline(text).fontWeight(.bold).fixedSize(horizontal: false, vertical: true)
        case .quote(let text):
            Self.inline(text)
                .foregroundColor(NotchPalette.ink.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 9)
                .overlay(alignment: .leading) { Capsule().fill(NotchPalette.ink.opacity(0.2)).frame(width: 2.5) }
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(size: 10.5, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            }
            .scrollIndicators(.never)
            .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Self.inline(cell).fontWeight(index == 0 ? .semibold : .regular).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .font(.system(size: 11.5))
            .padding(10)
            .background(NotchPalette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .gap:
            Color.clear.frame(height: 3)
        }
    }

    private static func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = .system(size: 11.5, design: .monospaced)
        }
        return Text(styled)
    }
}
