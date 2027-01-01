import SwiftUI

/// 새 세션 시트: an agent, one of the Mac's projects and the first message. The session opens in the
/// Mac's terminal, and here once the Mac lists it.
struct NewSessionSheet: View {
    let link: MacLink
    let open: (String) -> Void
    @State private var agent = Self.firstAgent
    @State private var project: MobileProject?
    @State private var model = Self.firstModel
    @State private var isCustomModel = false
    @State private var customModel = ""
    @State private var effort: String?
    @State private var mode: PermissionMode?
    @AppStorage("newSessionTerminal") private var savedTerminal = ""
    @State private var prompt = Self.firstPrompt
    @State private var starting = false
    @State private var outcome: Outcome?
    /// Its answer got lost: asked again, the Mac starts nothing twice.
    @State private var unanswered: MobileLaunchRequest?
    @State private var closed = false
    @Environment(\.colorScheme) private var scheme
    @FocusState private var writing: Bool
    @Environment(\.dismiss) private var dismiss

    private enum PermissionMode: String, CaseIterable {
        case auto, acceptEdits, plan, turbo

        var title: String {
            switch self {
            case .auto: L("자동", "Auto")
            case .acceptEdits: L("편집 자동 허용", "Accept Edits")
            case .plan: L("계획", "Plan")
            case .turbo: L("터보", "Turbo")
            }
        }
    }

    private enum Outcome: Equatable {
        /// It runs on the Mac, which doesn't list it yet.
        case started
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let offered = link.projects {
                        agents(offered.agents)
                        choices(offered.recentProjects,
                                terminals: offered.terminals ?? [],
                                defaultTerminal: offered.defaultTerminal,
                                models: offered.models?[agent.rawValue] ?? [])
                        message
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: PageLayout.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { footer }
            .background { ScreenWash() }
            .navigationTitle(L("새 세션", "New Session"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
            }
        }
        .interactiveDismissDisabled(starting || !blank)
        .task {
            await link.refreshProjects()
            guard let offered = link.projects else {
                outcome = .failed(link.fetchError ?? L("맥에서 새 세션 시작이 비활성화됨.", "New sessions are turned off on the Mac."))
                return
            }
            if !offered.agents.contains(agent), let first = offered.agents.first { agent = first }
            if project.map(offered.recentProjects.contains) != true { project = offered.recentProjects.first }
        }
        .onChange(of: agent) {
            model = nil
            isCustomModel = false
            customModel = ""
            effort = nil
            mode = nil
        }
        .onDisappear { closed = true }
    }

    // MARK: What and where

    private func agents(_ offered: [MobileAgent]) -> some View {
        HStack(spacing: 0) {
            ForEach(offered, id: \.self) { choice in
                Button { withAnimation(.smooth(duration: 0.25)) { agent = choice } } label: {
                    HStack(spacing: 7) {
                        AgentMark(agent: choice, size: 16)
                            // Its ink is the pill's text there.
                            .environment(\.colorScheme, choice == agent ? inverse : scheme)
                        Text(choice.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .inkPill(choice == agent)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice == agent ? .isSelected : [])
            }
        }
        .choiceTrack()
        .disabled(starting)
    }

    private var inverse: ColorScheme { scheme == .dark ? .light : .dark }

    private static let customTag = "__custom__"

    private func choices(_ projects: [MobileProject], terminals: [MobileTerminalChoice],
                         defaultTerminal: String?, models: [MobileModelChoice]) -> some View {
        let selectedChoice = model.flatMap { id in models.first(where: { $0.id == id }) }
        let efforts = selectedChoice?.efforts
            ?? (agent == .codex ? ["low", "medium", "high", "xhigh", "max", "ultra"] : ["low", "medium", "high", "xhigh", "max"])
        let activeTerminal = terminals.first { $0.id == savedTerminal }
        let defaultTerminalName = defaultTerminal.flatMap { id in terminals.first(where: { $0.id == id })?.name }
        let defaultTerminalLabel = defaultTerminalName.map { L("맥 기본값 (\($0))", "Mac Default (\($0))") } ?? L("맥 기본값", "Mac Default")
        return VStack(spacing: 0) {
            NavigationLink { ProjectPicker(projects: projects, picked: $project) } label: {
                row(L("프로젝트", "Project"), symbol: "chevron.right") {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(project?.title ?? L("없음", "None")).font(TextStep.title)
                        if let project, project.path != "~" { Text(project.path).supportText().truncationMode(.middle) }
                    }
                }
            }
            .disabled(projects.isEmpty)
            if !terminals.isEmpty {
                Hairline().padding(.leading, 14)
                Menu {
                    Picker(L("터미널", "Terminal"), selection: Binding<String>(
                        get: { activeTerminal?.id ?? "" },
                        set: { savedTerminal = $0 }
                    )) {
                        Text(defaultTerminalLabel).tag("")
                        Divider()
                        ForEach(terminals) { choice in Text(choice.name).tag(choice.id) }
                    }
                } label: {
                    row(L("터미널", "Terminal"), symbol: "chevron.up.chevron.down") {
                        Text(activeTerminal?.name ?? defaultTerminalLabel).font(TextStep.title).truncationMode(.middle)
                    }
                }
            }
            Hairline().padding(.leading, 14)
            Menu {
                Picker(L("모델", "Model"), selection: Binding<String?>(
                    get: { isCustomModel ? Self.customTag : model },
                    set: { next in
                        if next == Self.customTag {
                            isCustomModel = true
                            model = nil
                        } else {
                            isCustomModel = false
                            model = next
                            if let effort, let allowed = models.first(where: { $0.id == next })?.efforts, !allowed.contains(effort) {
                                self.effort = nil
                            }
                        }
                    }
                )) {
                    Text(L("맥 기본값", "Mac Default")).tag(String?.none)
                    ForEach(models) { choice in Text(choice.name).tag(Optional(choice.id)) }
                    Divider()
                    Text(L("직접 입력…", "Custom ID…")).tag(Optional(Self.customTag))
                }
            } label: {
                let labelText: String = {
                    if isCustomModel {
                        let trimmed = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? L("직접 입력", "Custom ID") : trimmed
                    }
                    return selectedChoice?.name ?? L("맥 기본값", "Mac Default")
                }()
                row(L("모델", "Model"), symbol: "chevron.up.chevron.down") {
                    Text(labelText).font(TextStep.title).truncationMode(.middle)
                }
            }
            if isCustomModel {
                Hairline().padding(.leading, 14)
                HStack(spacing: 8) {
                    Text(L("모델 ID", "Model ID")).font(.subheadline).foregroundStyle(Color.primary.opacity(0.8)).fixedSize()
                    TextField(agent == .claude ? "claude-opus-5-6" : agent == .codex ? "gpt-6.3-astra" : "gemini-4-neon", text: $customModel)
                        .font(.system(.subheadline, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
            }
            if !efforts.isEmpty {
                Hairline().padding(.leading, 14)
                Menu {
                    Picker(L("추론 강도", "Effort"), selection: $effort) {
                        Text(L("맥 기본값", "Mac Default")).tag(String?.none)
                        ForEach(efforts, id: \.self) { level in Text(Self.effortTitle(level)).tag(Optional(level)) }
                    }
                } label: {
                    row(L("추론 강도", "Effort"), symbol: "chevron.up.chevron.down") {
                        Text(effort.map(Self.effortTitle) ?? L("맥 기본값", "Mac Default")).font(TextStep.title)
                    }
                }
            }
            if agent == .claude || agent == .gemini {
                let turbo = agent == .gemini ? link.projects?.geminiDefaultsToTurbo : nil
                let defaultMode = turbo == true ? L("맥 기본값 (터보)", "Mac Default (Turbo)") : L("맥 기본값", "Mac Default")
                Hairline().padding(.leading, 14)
                Menu {
                    Picker(L("권한 모드", "Permission Mode"), selection: $mode) {
                        Text(defaultMode).tag(PermissionMode?.none)
                        ForEach(PermissionMode.allCases.filter { $0 != .turbo || turbo != nil }, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                } label: {
                    row(L("권한 모드", "Permission Mode"), symbol: "chevron.up.chevron.down") {
                        Text(mode?.title ?? defaultMode).font(TextStep.title)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .tile()
        .disabled(starting)
    }

    private func row(_ name: String, symbol: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.subheadline).foregroundStyle(Color.primary.opacity(0.8)).fixedSize()
            Spacer(minLength: 8)
            value()
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("첫 메시지", "First message"), text: $prompt, axis: .vertical)
                .lineLimit(6...16)
                .focused($writing)
                .disabled(starting)
            if !fits { MessageSize(message: words, fits: false) }
        }
        .tilePadding()
        .contentShape(Rectangle())
        .onTapGesture { writing = true }
        .tile()
        .onChange(of: prompt) { if !starting { outcome = nil } }
    }

    // MARK: Starting

    private var footer: some View {
        VStack(spacing: 10) {
            switch outcome {
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.circle.fill").foregroundStyle(StateInk.danger)
            case .started:
                Label(L("맥 터미널에서 시작함. 맥에서 확인이 필요할 수 있음.", "Started in the Mac's terminal. It may need a confirmation there."),
                      systemImage: "checkmark.circle.fill").foregroundStyle(StateInk.done)
            case nil: EmptyView()
            }
            Button { if outcome == .started { dismiss() } else { start() } } label: {
                HStack(spacing: 8) {
                    if starting {
                        ProgressView().tint(Color(.systemBackground))
                        Text(L("시작하는 중", "Starting"))
                    } else {
                        Text(outcome == .started ? L("완료", "Done") : L("실행", "Run"))
                    }
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(.systemBackground))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(Color.primary.opacity(ready || starting ? 0.92 : 0.25)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
        }
        .font(TextStep.body)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: PageLayout.maxWidth)
        .animation(.smooth(duration: 0.25), value: outcome)
    }

    private var words: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var blank: Bool { words.isEmpty }
    private var fits: Bool { words.count <= MobilePromptRequest.maxCharacters }
    private var ready: Bool { outcome == .started || !starting && !blank && fits && project != nil }

    private static func effortTitle(_ level: String) -> String {
        switch level {
        case "low": L("낮음 (low)", "Low")
        case "medium": L("보통 (medium)", "Medium")
        case "high": L("높음 (high)", "High")
        case "xhigh": L("매우 높음 (xhigh)", "Extra High")
        case "max": L("최대 (max)", "Max")
        case "ultra": L("울트라 (ultra)", "Ultra")
        case "persistent": L("지속 (persistent)", "Persistent")
        default: level
        }
    }

    private var effectiveModel: String? {
        if isCustomModel {
            let trimmed = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return model
    }

    private var effectiveTerminal: String? {
        guard !savedTerminal.isEmpty,
              let terminals = link.projects?.terminals,
              terminals.contains(where: { $0.id == savedTerminal }) else { return nil }
        return savedTerminal
    }

    private func start() {
        guard let project else { return }
        var request = MobileLaunchRequest(agent: agent.rawValue, projectPath: project.path, prompt: words,
                                          permissionMode: (agent == .claude || agent == .gemini) ? mode?.rawValue : nil,
                                          model: effectiveModel,
                                          effort: effort,
                                          terminal: effectiveTerminal,
                                          requestID: unanswered?.requestID ?? "")
        if request != unanswered { request.requestID = UUID().uuidString }
        starting = true
        outcome = nil
        writing = false
        Task {
            let result = await link.launch(request, in: project)
            unanswered = nil
            starting = false
            switch result {
            case .listed(let session):
                guard !closed else { return }
                dismiss()
                open(session)
            case .started: outcome = .started
            case .unknown:
                unanswered = request
                outcome = .failed(L("시작됐는지 확인하지 못함. 맥에서 확인 필요.", "Couldn't tell whether it started. Check on the Mac."))
            case .failed(let why): outcome = .failed(why)
            }
        }
    }

    /// `-demoNewSessionAgent <agent>` and `-demoNewSessionModel <id>` pick them, in a DEBUG build.
    private static var firstAgent: MobileAgent {
        #if DEBUG
        MacLink.demoArgument("-demoNewSessionAgent").flatMap(MobileAgent.init) ?? .claude
        #else
        .claude
        #endif
    }

    private static var firstModel: String? {
        #if DEBUG
        MacLink.demoArgument("-demoNewSessionModel")
        #else
        nil
        #endif
    }

    /// `-demoNewSession <text>` opens the sheet with it, in a DEBUG build.
    private static var firstPrompt: String {
        #if DEBUG
        MacLink.demoArgument("-demoNewSession") ?? ""
        #else
        ""
        #endif
    }
}

private struct ProjectPicker: View {
    let projects: [MobileProject]
    @Binding var picked: MobileProject?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespaces)
        let found = words.isEmpty ? projects : projects.filter {
            $0.title.localizedCaseInsensitiveContains(words) || $0.path.localizedCaseInsensitiveContains(words)
        }
        ScrollView {
            Group {
                if found.isEmpty {
                    Text(L("일치하는 프로젝트 없음", "No matching projects")).foregroundStyle(.secondary).padding(.top, 20)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(found) { project in
                            if project != found.first { Hairline().padding(.leading, 14) }
                            row(project)
                        }
                    }
                    .tile()
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: PageLayout.maxWidth)
            .frame(maxWidth: .infinity)
        }
        .background { ScreenWash() }
        .navigationTitle(L("프로젝트", "Project"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L("프로젝트 검색", "Search projects"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    private func row(_ project: MobileProject) -> some View {
        Button {
            picked = project
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.title).font(TextStep.title)
                    Text(project.path).supportText().truncationMode(.middle)
                }
                Spacer(minLength: 6)
                if project == picked { Image(systemName: "checkmark").font(.footnote.weight(.semibold)) }
            }
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(project == picked ? .isSelected : [])
    }
}

private extension MobileProject {
    var title: String { path == "~" ? L("홈", "Home") : name }
}

/// + beside 설정, while the Mac starts sessions for this phone.
struct NewSessionButton: ViewModifier {
    let link: MacLink
    let shown: Bool
    let open: (String) -> Void
    @State private var showing = Self.demoShown

    private static var demoShown: Bool {
        #if DEBUG
        CommandLine.arguments.contains("-demoNewSession")
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        content
            .toolbar {
                if shown, link.fetchError == nil, link.status?.features?.sessionLaunch == true {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showing = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel(L("새 세션", "New Session"))
                    }
                }
            }
            .sheet(isPresented: $showing) { NewSessionSheet(link: link, open: open) }
    }
}
