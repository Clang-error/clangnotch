import SwiftUI

/// What is asked about a session, from its row's menu or its conversation.
enum SessionAsk: Equatable {
    /// `MobileSession.id` or `MobileOpenTerminal.id`.
    case close(String, title: String)
    case model(String)

    var session: String {
        switch self { case .close(let id, _), .model(let id): id }
    }
}

/// Said for a moment at the bottom of the screen.
struct SessionToast: Equatable {
    let id = UUID()
    let text: String
    var failed = false
}

extension MobileSession {
    /// "Opus 5.6 high", as the agents' own screens say it.
    var modelLine: String? {
        model.map { [$0, effort].compactMap { $0 }.joined(separator: " ") }
    }
}

enum EffortName {
    static func title(_ level: String) -> String {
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
}

/// 모델 변경 and 세션 닫기, where the Mac takes them for the session.
struct SessionActionButtons: View {
    let link: MacLink
    let session: MobileSession

    var body: some View {
        if session.takesModel(link) {
            Button(L("모델 변경", "Change Model"), systemImage: "cpu") { link.asking = .model(session.id) }
        }
        if session.closes == true {
            Button(L("세션 닫기", "Close Session"), systemImage: "xmark.circle", role: .destructive) {
                link.asking = .close(session.id, title: session.title ?? session.project)
            }
        }
    }
}

/// 세션 닫기 for an agent without a session row.
struct CloseTerminalButton: View {
    let link: MacLink
    let terminal: MobileOpenTerminal

    var body: some View {
        if terminal.closes == true {
            Button(L("세션 닫기", "Close Session"), systemImage: "xmark.circle", role: .destructive) {
                link.asking = .close(terminal.id, title: terminal.title ?? terminal.folder)
            }
        }
    }
}

extension MobileSession {
    @MainActor func takesModel(_ link: MacLink) -> Bool { closes == true && link.status?.features?.agentControl == true }
}

/// Over the whole tab: the row a question came from can leave the list before its answer.
struct SessionActions: ViewModifier {
    let link: MacLink
    /// The title stays in the alert while it goes.
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: link.asking) { if case .close(_, let title) = link.asking { self.title = title } }
            .alert(L("세션을 닫을까요?", "Close the session?"), isPresented: closing, presenting: link.asking) { asked in
                Button(L("닫기", "Close"), role: .destructive) { close(asked.session) }
                Button(L("취소", "Cancel"), role: .cancel) {}
            } message: { _ in
                Text(L("맥 터미널에서 \(title) 세션을 종료함. 진행 중인 작업은 중단되고 대화는 남음.",
                       "Ends \(title) in the Mac's terminal. Running work stops; the conversation is kept."))
            }
            .sheet(isPresented: choosing) { if let asked = link.asking { ModelSheet(link: link, sessionID: asked.session) } }
            .modifier(ToastView(toast: link.toast))
            #if DEBUG
            // `-demoAsk model` (or close), about the demo's resting session.
            .task {
                switch MacLink.demoArgument("-demoAsk") {
                case "model": link.asking = .model("5")
                case "close": link.asking = .close("5", title: link.status?.sessions.first { $0.id == "5" }?.title ?? "")
                default: break
                }
            }
            #endif
    }

    private var closing: Binding<Bool> {
        Binding { if case .close = link.asking { true } else { false } } set: { if !$0, case .close = link.asking { link.asking = nil } }
    }

    private var choosing: Binding<Bool> {
        Binding { if case .model = link.asking { true } else { false } } set: { if !$0, case .model = link.asking { link.asking = nil } }
    }

    private func close(_ session: String) {
        Task {
            let reply = await link.closeSession(session)
            link.toast = switch (reply?.ok, reply?.reason) {
            case (true, _): SessionToast(text: L("세션을 닫음.", "Session closed."))
            case (nil, _): SessionToast(text: L("맥이 응답하지 않아 닫혔는지 알 수 없음.", "The Mac didn't answer; it may or may not have closed."), failed: true)
            case (_, "unconfirmed"): SessionToast(text: L("종료를 요청했지만 아직 닫히지 않음.", "Asked to end, but it is still open."), failed: true)
            default: SessionToast(text: L("맥에서 이 세션을 닫을 수 없음.", "The Mac can't close this session."), failed: true)
            }
        }
    }
}

private struct ToastView: ViewModifier {
    let toast: SessionToast?
    @State private var shown: SessionToast?
    @Environment(\.tabBarHeight) private var tabBarHeight

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let shown {
                    Label { Text(shown.text) } icon: {
                        Image(systemName: shown.failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(shown.failed ? StatePalette.waiting : StatePalette.done)
                    }
                    .font(TextStep.title)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(minHeight: 42)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.bottom, tabBarHeight + 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .task(id: toast) {
                guard let toast else { return }
                withAnimation(.smooth(duration: 0.3)) { shown = toast }
                try? await Task.sleep(for: .seconds(toast.failed ? 4 : 1.8))
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.3)) { shown = nil }
            }
    }
}

/// 모델 변경: what a resting session thinks with from its next turn on.
private struct ModelSheet: View {
    let link: MacLink
    let sessionID: String
    @State private var model: String?
    @State private var effort: String?
    @State private var prompt: MobilePromptState?
    @State private var loaded = false
    @State private var changing = false
    @State private var trouble: String?
    @Environment(\.dismiss) private var dismiss

    private var session: MobileSession? { link.status?.sessions.first { $0.id == sessionID } }
    private var agent: MobileAgent? { session?.agent }
    private var models: [MobileModelChoice] { agent.flatMap { link.models?[$0.rawValue] } ?? [] }

    private var efforts: [String] {
        if let model { return models.first { $0.id == model }?.efforts ?? [] }
        return agent == .codex ? ["low", "medium", "high", "xhigh", "max", "ultra"] : ["low", "medium", "high", "xhigh", "max"]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                VStack(spacing: 0) {
                    menu(L("모델", "Model"), value: models.first { $0.id == model }?.name ?? session?.model ?? L("그대로", "Unchanged")) {
                        Picker(L("모델", "Model"), selection: $model) {
                            Text(session?.model.map { L("그대로 (\($0))", "Unchanged (\($0))") } ?? L("그대로", "Unchanged")).tag(String?.none)
                            ForEach(models) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    if !efforts.isEmpty {
                        Hairline().padding(.leading, 14)
                        menu(L("추론 강도", "Effort"), value: (effort ?? session?.effort).map(EffortName.title) ?? L("그대로", "Unchanged")) {
                            Picker(L("추론 강도", "Effort"), selection: $effort) {
                                Text(session?.effort.map { L("그대로 (\($0))", "Unchanged (\($0))") } ?? L("그대로", "Unchanged")).tag(String?.none)
                                ForEach(efforts, id: \.self) { Text(EffortName.title($0)).tag(Optional($0)) }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .tile()
                .disabled(changing)
                if let line {
                    Text(line)
                        .font(TextStep.body)
                        .foregroundStyle(trouble == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(StatePalette.waiting))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                }
                Spacer(minLength: 0)
                Button { change() } label: {
                    HStack(spacing: 8) {
                        if changing { ProgressView().tint(Color(.systemBackground)) }
                        Text(changing ? L("변경하는 중", "Changing") : L("변경", "Change"))
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color(.systemBackground))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Capsule().fill(Color.primary.opacity(ready || changing ? 0.92 : 0.25)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!ready)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: PageLayout.maxWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { ScreenWash() }
            .navigationTitle(L("모델 변경", "Change Model"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(changing)
        .onChange(of: model) { if let effort, !efforts.contains(effort) { self.effort = nil } }
        .onChange(of: [model, effort]) { trouble = nil }
        .task { await link.refreshModels() }
        .task {
            while !Task.isCancelled {
                if !changing {
                    switch await link.promptState(sessionID) {
                    case .state(let state): prompt = state
                    case .none: prompt = nil
                    case .failed: break
                    }
                    loaded = true
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func menu(_ name: String, value: String, @ViewBuilder picker: () -> some View) -> some View {
        Menu { picker() } label: {
            HStack(spacing: 10) {
                Text(name).font(.subheadline).foregroundStyle(Color.primary.opacity(0.8)).fixedSize()
                Spacer(minLength: 8)
                Text(value).font(TextStep.title).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
    }

    private var ready: Bool { !changing && (model != nil || effort != nil) && prompt?.target != nil && prompt?.takesModel == true }

    private var line: String? {
        if let trouble { return trouble }
        guard loaded else { return nil }
        guard let prompt, prompt.takesModel == true else { return L("이 세션은 모바일에서 모델을 변경할 수 없음.", "This session's model can't be changed from here.") }
        switch prompt.blocked.flatMap(MobilePromptState.Block.init(rawValue:)) {
        case .draft: return Self.refusal(.draft)
        case .covered: return Self.refusal(.covered)
        case .asking: return Self.refusal(.asking)
        case .working: return L("작업이 끝나면 변경할 수 있음.", "It can be changed once the work is done.")
        default: return agent == .gemini ? L("맥의 Gemini 기본 모델도 함께 변경됨.", "Gemini's default model on the Mac changes too.") : nil
        }
    }

    private func change() {
        guard let target = prompt?.target else { return }
        changing = true
        trouble = nil
        Task {
            let state = await link.setModel(model, effort: effort, of: sessionID, target: target)
            changing = false
            switch state {
            case .taken:
                link.toast = SessionToast(text: L("모델을 변경함.", "Model changed."))
                dismiss()
            case .failed(.refused(let reason)): trouble = Self.refusal(reason.flatMap(MobilePromptReply.Reason.init(rawValue:)))
            case .failed(.offline): trouble = L("맥에 연결할 수 없어 변경하지 못함.", "Can't reach the Mac; not changed.")
            case .failed(.typed): trouble = L("맥 입력칸에 /model이 남아 있음. 맥에서 확인 필요.", "/model is still in the Mac's prompt box. Check on the Mac.")
            default: trouble = L("변경됐는지 확인하지 못함. 맥에서 확인 필요.", "Couldn't tell whether it changed. Check on the Mac.")
            }
        }
    }

    private static func refusal(_ reason: MobilePromptReply.Reason?) -> String {
        switch reason {
        case .model: L("맥의 모델 목록에 없거나 지원하지 않는 강도임.", "The Mac's list doesn't have that model or effort.")
        case .draft: L("맥 입력칸에 쓰던 글이 있어 변경할 수 없음.", "Can't change it: the Mac's prompt box has unsent text.")
        case .covered: L("맥 세션에 다른 화면이 열려 있어 변경할 수 없음.", "Can't change it: another screen is open on the Mac.")
        case .asking: L("맥에서 답을 기다리는 중이라 변경할 수 없음.", "Can't change it: the session waits for an answer.")
        case .working, .busy: L("작업 중이라 변경할 수 없음.", "Can't change it while the session is working.")
        case .changed: L("맥에서 대화가 더 진행됨. 다시 시도 필요.", "The conversation moved on at the Mac. Try again.")
        default: L("지금은 변경할 수 없음.", "Can't be changed now.")
        }
    }
}
