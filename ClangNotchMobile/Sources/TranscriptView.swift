import SwiftUI

struct TranscriptRoute: Hashable {
    let session: String
}

/// A session's conversation, asked of the Mac when it opens (`POST /transcript`): the person's
/// prompts as bubbles, the agent's words beside its mark, each run of tools folded into one
/// capsule. Scrolled to the top, it asks for the page before. A question the Mac can answer takes
/// a pick here (`POST /answer`).
struct TranscriptView: View {
    let link: MacLink
    let sessionID: String
    @State private var items: [MobileTranscriptItem] = []
    @State private var before: Int?
    /// The newest page's own cursor: `before` differs once an earlier page is in.
    @State private var newestBefore: Int?
    @State private var loaded = false
    @State private var failed = false
    @State private var loadingOlder = false
    @State private var position: String?
    @State private var openTools: Set<String> = []
    /// The question the session waits on, from the newest page, when the Mac can answer it.
    @State private var question: MobileQuestion?

    private var session: MobileSession? { link.status?.sessions.first { $0.id == sessionID } }

    var body: some View {
        Group {
            // The scroll view starts once the first page is in, so it opens at the bottom.
            if loaded {
                conversation
            } else if failed {
                Text(L("대화를 불러오지 못함.", "Couldn't get the conversation."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { ScreenWash() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { title }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await loadNewest() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .task { await loadNewest() }
        // The session asked, was answered or finished: the newest page again. Not while earlier
        // pages are open, unless a question came or went. The Mac can take its question's hook
        // seconds after the session shows it waiting (auto mode judges it first).
        .onChange(of: session?.state) { old, new in
            let asking = old == .asking || new == .asking
            guard asking || before == newestBefore else { return }
            Task {
                await loadNewest()
                for _ in 0..<10 where session?.state == .asking && question == nil {
                    try? await Task.sleep(for: .seconds(1.5))
                    await loadNewest()
                }
            }
        }
    }

    private var conversation: some View {
        let rows = Self.rows(Self.dropping(question, from: items))
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if before != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        // Again for each new place: a short page can leave the spinner in view.
                        .task(id: before) { await loadOlder() }
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    view(row, after: index > 0 ? rows[index - 1] : nil, last: index == rows.count - 1)
                }
                if let question {
                    AnswerableQuestion(question: question) { picks in
                        guard await link.answer(sessionID, question: question.id, picks: picks) else { return false }
                        await link.refresh()
                        return true
                    }
                    .id(question.id)
                }
            }
            .scrollTargetLayout()
            .padding(.top, 8)
            .tabPage()
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition(id: $position)
        .safeAreaInset(edge: .bottom) { stateCapsule }
    }

    // MARK: Loading

    private func loadNewest() async {
        guard let page = await link.transcript(sessionID, before: nil) else {
            failed = !loaded
            return
        }
        failed = false
        let first = !loaded
        items = page.items
        before = page.before
        newestBefore = page.before
        question = page.question
        loaded = true
        if !first {
            withTransaction(\.scrollTargetAnchor, .bottom) { position = Self.rows(page.items).last?.id }
        }
    }

    /// A page can come back empty when the Mac stopped at what it reads per request: ask on.
    private func loadOlder() async {
        guard !loadingOlder, loaded else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        let start = before
        var cursor = before
        var older: [MobileTranscriptItem] = []
        while let place = cursor, older.isEmpty {
            guard let page = await link.transcript(sessionID, before: place), page.before != place else { return }
            older = page.items
            cursor = page.before
        }
        // The newest page came anew meanwhile: this one belongs above the old list.
        guard before == start else { return }
        // Anchored at the bottom, the scroll view keeps what shows in place as the page goes in above.
        items = older + items
        before = cursor
    }

    // MARK: Rows

    private enum Row: Identifiable {
        case item(MobileTranscriptItem)
        case tools([MobileTranscriptItem])

        /// A run of tools goes by its last one: a page above can only add to its start.
        var id: String {
            switch self {
            case .item(let item): item.id
            case .tools(let tools): "tools." + (tools.last?.id ?? "")
            }
        }

        var at: Date? {
            switch self {
            case .item(let item): item.at
            case .tools(let tools): tools.first?.at
            }
        }
    }

    private static func rows(_ items: [MobileTranscriptItem]) -> [Row] {
        var rows: [Row] = []
        for item in items {
            if item.kind == .tool {
                if case .tools(let run) = rows.last {
                    rows[rows.count - 1] = .tools(run + [item])
                } else {
                    rows.append(.tools([item]))
                }
            } else {
                rows.append(.item(item))
            }
        }
        return rows
    }

    @ViewBuilder
    private func view(_ row: Row, after previous: Row?, last: Bool) -> some View {
        if let at = row.at, Self.startsAnew(at, after: previous?.at) {
            Text(at, format: Self.stamp(at))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
        switch row {
        case .item(let item):
            switch item.kind {
            case .prompt:
                PromptBubble(text: item.text)
            case .question:
                let waiting = last && session?.state == .asking
                QuestionTile(item: item, agent: session?.agent ?? .claude, waiting: waiting)
            default:
                AnswerLine(text: item.text, agent: session?.agent ?? .claude, marked: !Self.isAnswer(previous))
            }
        case .tools(let tools):
            let id = row.id
            ToolRun(tools: tools, open: openTools.contains(id)) {
                withAnimation(.smooth(duration: 0.25)) {
                    if openTools.contains(id) { openTools.remove(id) } else { openTools.insert(id) }
                }
            }
        }
    }

    /// The answerable question draws the transcript's own copy of it, wherever it sits: tools
    /// can follow a Codex question that waits in the background.
    private static func dropping(_ question: MobileQuestion?, from items: [MobileTranscriptItem]) -> [MobileTranscriptItem] {
        guard let question else { return items }
        let texts = Set(question.parts.map(\.text))
        return items.filter { $0.kind != .question || !texts.contains($0.text) }
    }

    private static func isAnswer(_ row: Row?) -> Bool {
        if case .item(let item) = row { return item.kind == .answer || item.kind == .question }
        return false
    }

    /// The first row, and one after a pause of 20 minutes, carry the time.
    private static func startsAnew(_ at: Date, after previous: Date?) -> Bool {
        guard let previous else { return true }
        return at.timeIntervalSince(previous) > 20 * 60
    }

    private static func stamp(_ at: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(at) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
    }

    // MARK: Header and state

    private var title: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                if let session { AgentMark(agent: session.agent, size: 16) }
                Text(session?.title ?? session?.project ?? "")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
            }
            if let session {
                HStack(spacing: 5) {
                    if session.title != nil {
                        Text(session.project).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let model = session.model {
                        Text(model)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(session.agent.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(session.agent.color.opacity(0.18)))
                    }
                    let environment = [session.environment, session.host].compactMap { $0 }.joined(separator: " · ")
                    if !environment.isEmpty {
                        Text(environment)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.28), lineWidth: 1))
                    }
                }
                .font(.caption)
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var stateCapsule: some View {
        if let session, session.state != .idle {
            let asking = session.state == .asking
            HStack(spacing: 7) {
                if asking {
                    Image(systemName: "questionmark.circle").font(.subheadline.weight(.semibold))
                } else {
                    Circle().fill(session.agent.color).frame(width: 8, height: 8)
                }
                Text(asking ? L("답 대기", "Waiting") : L("작업 중", "Working"))
                if let since = session.since {
                    Text(since, style: .timer).monospacedDigit()
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(asking ? Color.orange : Color.primary)
            .fixedSize()
            .padding(.horizontal, 16)
            .frame(height: 42)
            .glassCapsule()
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Pieces

private struct PromptBubble: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6,
                                           topTrailingRadius: 20, style: .continuous)
        HStack {
            Spacer(minLength: 56)
            Text(text)
                .font(.body.weight(.medium))
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(shape.fill(scheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.75)))
                .overlay(shape.strokeBorder(scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.9), lineWidth: 1))
        }
    }
}

private struct AnswerLine: View {
    let text: String
    let agent: MobileAgent
    /// Only the first of the agent's lines in a row carries the mark.
    let marked: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentMark(agent: agent, size: 18)
                .opacity(marked ? 1 : 0)
                .padding(.top, 2)
            MarkdownText(text: text)
        }
    }
}

private struct ToolRun: View {
    let tools: [MobileTranscriptItem]
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal").font(.caption.weight(.semibold))
                    Text(L("도구 \(tools.count)개", "\(tools.count) tools"))
                    Text(Self.names(tools))
                        .foregroundStyle(.secondary)
                        .fontWeight(.regular)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .glassCapsule()
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(tools) { tool in
                        HStack(spacing: 7) {
                            Image(systemName: Self.symbol(tool.text))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(tool.text).font(.footnote.weight(.semibold))
                            if let detail = tool.detail {
                                Text(detail)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tile(cornerRadius: 16)
            }
        }
        .padding(.leading, 28)
    }

    private static func names(_ tools: [MobileTranscriptItem]) -> String {
        var seen = Set<String>()
        return tools.map(\.text).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    private static func symbol(_ name: String) -> String {
        switch name.lowercased() {
        case "bash", "exec", "exec_command", "shell", "run_command", "monitor": "terminal"
        case "read", "view_file", "read_file", "view_image": "doc.text"
        case "edit", "write", "multiedit", "apply_patch", "write_to_file", "replace_file_content", "notebookedit": "pencil"
        case "grep", "glob", "grep_search", "find_by_name", "list_dir", "websearch", "search_web": "magnifyingglass"
        case "agent", "task", "spawn_agent": "person.2"
        case "webfetch", "read_url_content": "globe"
        default: "wrench.and.screwdriver"
        }
    }
}

private struct QuestionTile: View {
    let item: MobileTranscriptItem
    let agent: MobileAgent
    /// The session waits on it now.
    let waiting: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: 18, height: 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "questionmark.circle")
                    Text(item.text)
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(waiting ? Color.orange : Color.primary)
                ForEach(Array((item.options ?? []).enumerated()), id: \.offset) { index, option in
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption2.weight(.bold))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.primary.opacity(0.1)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label).font(.subheadline.weight(.semibold))
                            if let detail = option.detail {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tile(cornerRadius: 18)
            .overlay {
                if waiting {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.orange.opacity(0.85), lineWidth: 1.5)
                }
            }
        }
    }
}

/// The question the session waits on, answered by a pick: a part that takes one sends on its
/// tap once every part has one, a part that takes several waits for 보내기.
private struct AnswerableQuestion: View {
    let question: MobileQuestion
    let send: ([[String]]) async -> Bool
    @State private var picks: [Int: [String]] = [:]
    @State private var sending = false
    @State private var sent = false
    @State private var refused = false

    private var complete: Bool { question.parts.indices.allSatisfy { !(picks[$0] ?? []).isEmpty } }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: 18, height: 1)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(question.parts.enumerated()), id: \.offset) { index, part in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "questionmark.circle")
                            Text(part.text)
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.orange)
                        ForEach(Array(part.options.enumerated()), id: \.offset) { number, option in
                            optionButton(option, number: number, part: index, multiSelect: part.multiSelect)
                        }
                    }
                }
                if question.parts.contains(where: \.multiSelect), !sent {
                    Button { Task { await submit() } } label: {
                        Text(L("보내기", "Send"))
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .inkPill(complete && !sending)
                    }
                    .buttonStyle(.plain)
                    .disabled(!complete || sending)
                }
                if refused {
                    Text(L("보내지 못함.", "Couldn't send."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tile(cornerRadius: 18)
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.orange.opacity(sent ? 0.3 : 0.85), lineWidth: 1.5)
            }
        }
    }

    private func optionButton(_ option: MobileTranscriptItem.Option, number: Int, part: Int, multiSelect: Bool) -> some View {
        let picked = picks[part]?.contains(option.label) == true
        return Button { pick(option.label, part: part, multiSelect: multiSelect) } label: {
            HStack(spacing: 8) {
                Image(systemName: picked ? (multiSelect ? "checkmark.square.fill" : "checkmark.circle.fill")
                                         : (multiSelect ? "square" : "circle"))
                    .foregroundStyle(picked ? Color.orange : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label).font(.subheadline.weight(.semibold))
                    if let detail = option.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(picked ? Color.orange.opacity(0.16) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(picked ? Color.orange.opacity(0.7) : Color.primary.opacity(0.14), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(sending || sent)
        .opacity(sent && !picked ? 0.5 : 1)
    }

    private func pick(_ label: String, part: Int, multiSelect: Bool) {
        refused = false
        if multiSelect {
            var labels = picks[part] ?? []
            if let index = labels.firstIndex(of: label) { labels.remove(at: index) } else { labels.append(label) }
            picks[part] = labels
            return
        }
        picks[part] = [label]
        guard complete, !question.parts.contains(where: \.multiSelect) else { return }
        Task {
            // The pick shows before it goes, as on the notch.
            try? await Task.sleep(for: .milliseconds(350))
            await submit()
        }
    }

    private func submit() async {
        guard complete, !sending, !sent else { return }
        sending = true
        let ok = await send(question.parts.indices.map { picks[$0] ?? [] })
        sending = false
        sent = ok
        refused = !ok
    }
}

/// An answer's Markdown: `Text` reads inline marks only, so fenced code, tables, lists and
/// headings are laid out here.
private struct MarkdownText: View {
    let text: String

    private enum Block {
        case text([String])
        /// Code and tables: one font, scrolled sideways rather than wrapped.
        case fixed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let lines):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in Self.line(line) }
                    }
                case .fixed(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(.footnote, design: .monospaced))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var lines: [String] = []
        var code: [String]?
        var table: [String] = []
        func flushText() { if !lines.isEmpty { blocks.append(.text(lines)); lines = [] } }
        func flushTable() { if !table.isEmpty { blocks.append(.fixed(table.joined(separator: "\n"))); table = [] } }
        for raw in text.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let open = code {
                    blocks.append(.fixed(open.joined(separator: "\n")))
                    code = nil
                } else {
                    flushText()
                    flushTable()
                    code = []
                }
            } else if code != nil {
                code?.append(raw)
            } else if trimmed.hasPrefix("|") {
                flushText()
                table.append(trimmed)
            } else {
                flushTable()
                if trimmed.isEmpty { flushText() } else { lines.append(raw) }
            }
        }
        if let open = code { blocks.append(.fixed(open.joined(separator: "\n"))) }
        flushTable()
        flushText()
        return blocks
    }

    @ViewBuilder
    private static func line(_ raw: String) -> some View {
        let indent = CGFloat(raw.prefix { $0 == " " }.count / 2) * 14
        let line = raw.trimmingCharacters(in: .whitespaces)
        if ["- ", "* ", "+ "].contains(where: { line.hasPrefix($0) }) {
            let rest = String(line.dropFirst(2))
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                inline(rest)
            }
            .padding(.leading, indent)
        } else if line.hasPrefix("#") {
            inline(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)).fontWeight(.bold)
        } else if line.hasPrefix(">") {
            inline(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(Color.primary.opacity(0.2)).frame(width: 3) }
        } else {
            inline(line).padding(.leading, indent)
        }
    }

    /// Inline code a size down on a faint fill, as the draft's.
    private static func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = .system(.subheadline, design: .monospaced)
            styled[run.range].backgroundColor = Color.primary.opacity(0.09)
        }
        return Text(styled)
    }
}
