import SwiftUI

/// An environment value so the question views stay free of the app's singletons (the layout
/// check compiles them on their own).
private struct NotchTypingKey: EnvironmentKey {
    static let defaultValue: @MainActor (Bool, UUID) -> Void = { _, _ in }
}

extension EnvironmentValues {
    /// Takes the keyboard for a text field (true) or gives it back; the UUID is the field's own.
    var notchTyping: @MainActor (Bool, UUID) -> Void {
        get { self[NotchTypingKey.self] }
        set { self[NotchTypingKey.self] = newValue }
    }
}

struct QuestionOptionsView: View {
    @ObservedObject var draft = QuestionDraft()
    let questions: [AgentInputQuestion]
    let sourceName: String
    let accentColor: Color
    /// Set while the agent's hook waits on the notch; the picks go back as
    /// `[question: label]` (a label list for multi-select).
    var onSubmit: (([String: Any]) -> Void)? = nil
    var openTitle: String? = nil
    var onOpen: (() -> Void)? = nil
    var goTitle: String? = nil
    var goIcon = "terminal"
    var onGo: (() -> Void)? = nil
    var scale: CGFloat = 1
    var onStep: ((Int) -> Void)? = nil
    var allowsCustom = false
    @Environment(\.notchTyping) private var notchTyping
    @State private var typingID = UUID()
    @State private var editing: Int?
    @FocusState private var fieldFocused: Bool
    @State private var advancing = false

    private var canSend: Bool {
        questions.indices.allSatisfy { draft.picks[$0]?.isEmpty == false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            if onSubmit != nil, !questions.isEmpty {
                // All laid out, one shown: the dropdown is sized once for the tallest. It
                // switches at once: a crossfade showed both for a moment.
                ZStack(alignment: .topLeading) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                        questionBlock(question, index: index)
                            .opacity(index == draft.step ? 1 : 0)
                            .allowsHitTesting(index == draft.step)
                            .accessibilityHidden(index != draft.step)
                    }
                }
            } else {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    if index > 0 { Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1) }
                    questionBlock(question, index: index)
                }
            }

            if questions.isEmpty {
                Text(L("\(sourceName)에서 확인", "See \(sourceName)"))
                    .font(.system(size: 11 * scale))
                    .foregroundColor(NotchPalette.ink.opacity(0.7))
            }
            footer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { onStep?(draft.step) }
        .onChange(of: draft.step) { _, now in onStep?(now) }
        // The keyboard goes back with the question (answered, folded, replaced).
        .onDisappear { if editing != nil { notchTyping(false, typingID) } }
    }

    private func questionBlock(_ question: AgentInputQuestion, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            VStack(alignment: .leading, spacing: 4 * scale) {
                if question.multiSelect || (onSubmit == nil && questions.count > 1) {
                    Text(question.multiSelect ? L("\(question.header) (복수 선택)", "\(question.header) (multiple choice)") : question.header)
                        .font(.system(size: 10.5 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
                Text(question.question)
                    .font(.system(size: 13 * scale, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1)
            VStack(alignment: .leading, spacing: 5 * scale) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                    if onSubmit != nil {
                        optionButton(option, picked: draft.picks[index]?.contains(optionIndex) == true,
                                     multiSelect: question.multiSelect) {
                            pick(optionIndex, in: index, multiSelect: question.multiSelect)
                        }
                        .popIn(.rise, delay: Double(min(optionIndex, 6)) * 0.035)
                    } else {
                        HStack(alignment: .top, spacing: 5) {
                            Circle()
                                .fill(NotchPalette.ink.opacity(0.5))
                                .frame(width: 4, height: 4)
                                .padding(.top, 5)
                            optionText(option)
                        }
                    }
                }
                if onSubmit != nil, allowsCustom {
                    customRow(index, multiSelect: question.multiSelect)
                        .popIn(.rise, delay: Double(min(question.options.count, 6)) * 0.035)
                }
            }
        }
    }

    private func customRow(_ index: Int, multiSelect: Bool) -> some View {
        let picked = draft.picks[index]?.contains(QuestionDraft.custom) == true
        let text = draft.customText[index] ?? ""
        return HStack(alignment: .firstTextBaseline, spacing: 8 * scale) {
            Image(systemName: picked ? (multiSelect ? "checkmark.square.fill" : "checkmark.circle.fill") : "pencil")
                .font(.system(size: 12 * scale, weight: .medium))
                .foregroundColor(picked ? accentColor : NotchPalette.ink.opacity(0.4))
            if editing == index {
                TextField(L("직접 입력", "Type an answer"),
                          text: Binding(get: { draft.customText[index] ?? "" }, set: { draft.customText[index] = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5 * scale, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                    .focused($fieldFocused)
                    .onSubmit { commitCustom(index, multiSelect: multiSelect) }
                    .onExitCommand { stopTyping() }
                Text(L("↩ 보내기", "↩ Send"))
                    .font(.system(size: 10.5 * scale))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            } else {
                Text(text.isEmpty ? L("직접 입력…", "Type an answer…") : text)
                    .font(.system(size: 11.5 * scale, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(text.isEmpty ? 0.5 : 1))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12 * scale)
        .padding(.vertical, 8 * scale)
        .notchPiece(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous),
                    fill: picked ? accentColor.opacity(0.2) : NotchPalette.ink.opacity(0.06),
                    tint: picked ? accentColor.opacity(0.3) : nil, slab: true)
        .overlay(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
            .stroke(editing == index ? accentColor.opacity(0.7) : picked ? accentColor.opacity(0.7) : .clear, lineWidth: 1.2))
        .contentShape(Rectangle())
        .onTapGesture {
            guard editing != index else { return }
            editing = index
            notchTyping(true, typingID)
            // Once the field is there.
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    private func stopTyping() {
        editing = nil
        fieldFocused = false
        notchTyping(false, typingID)
    }

    private func commitCustom(_ index: Int, multiSelect: Bool) {
        let text = (draft.customText[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft.customText[index] = text
        stopTyping()
        if multiSelect {
            draft.picks[index, default: []].insert(QuestionDraft.custom)
        } else {
            pick(QuestionDraft.custom, in: index, multiSelect: false)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if onSubmit != nil, draft.step > 0 {
                Button { draft.step -= 1 } label: {
                    Label(L("이전", "Back"), systemImage: "chevron.left")
                        .font(.system(size: 11.5 * scale, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.75))
                        .padding(.horizontal, 10)
                        .frame(height: 28 * scale)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(NotchPalette.ink.opacity(0.22)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let onOpen {
                Button(action: onOpen) {
                    Label(openTitle ?? L("\(sourceName)에서 답하기", "Answer in \(sourceName)"),
                          systemImage: "arrow.up.right.square")
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .foregroundColor(accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .notchPiece(RoundedRectangle(cornerRadius: 6), fill: NotchPalette.ink.opacity(0.06))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if onGo != nil {
                // The go button beside it does the going; this only says where to answer.
                // With 직접 입력 there are no other answers to give elsewhere.
                if onSubmit == nil || !allowsCustom {
                    Text(onSubmit == nil ? L("\(sourceName)에서 답하기", "Answer in \(sourceName)")
                                         : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)"))
                        .font(.system(size: 10.5 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
            } else if onSubmit != nil && allowsCustom {
                EmptyView()
            } else {
                Label(onSubmit == nil ? L("\(sourceName)에서 답하기", "Answer in \(sourceName)")
                                      : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)"),
                      systemImage: "arrow.up.right.square")
                    .font(.system(size: 10.5 * scale, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
            Spacer(minLength: 0)
            if onSubmit != nil, questions.indices.contains(draft.step), questions[draft.step].multiSelect {
                let last = draft.step == questions.count - 1
                let ready = draft.picks[draft.step]?.isEmpty == false && (!last || canSend)
                Button { if last { submit() } else { draft.step += 1 } } label: {
                    Text(last ? L("보내기", "Send") : L("다음", "Next"))
                        .font(.system(size: 11.5 * scale, weight: .semibold))
                        .foregroundColor(ready ? .black : NotchPalette.ink.opacity(0.4))
                        .padding(.horizontal, 14)
                        .frame(height: 28 * scale)
                        .notchPiece(RoundedRectangle(cornerRadius: 10, style: .continuous),
                                    fill: ready ? accentColor : NotchPalette.ink.opacity(0.08))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!ready)
            }
            if let onGo, let goTitle {
                PeekBarButton(title: goTitle, icon: goIcon, height: 28 * scale, action: onGo)
                    .fixedSize()
                    .newHighlight(delay: 0.25)
                    .help(L("질문이 나온 터미널이나 앱으로 이동", "Go to the terminal or app running the agent that asked"))
                    // Clear of the 크기 손잡이 in the corner.
                    .padding(.trailing, onSubmit != nil ? 18 : 0)
            }
        }
    }

    private func optionText(_ option: AgentInputOption) -> some View {
        VStack(alignment: .leading, spacing: 2 * scale) {
            Text(option.label)
                .font(.system(size: 10 * scale, weight: .semibold))
                .foregroundColor(NotchPalette.ink.opacity(0.9))
            if !option.description.isEmpty {
                Text(option.description)
                    .font(.system(size: 10 * scale))
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
            }
        }
    }

    private func optionButton(_ option: AgentInputOption, picked: Bool, multiSelect: Bool,
                              action: @escaping () -> Void) -> some View {
        // The whole row takes the click as its own tap gesture, not a Button: a Button under
        // the surface's tap gesture only took clicks on its circle, the label's text passing
        // them to the surface. A child's gesture goes before its ancestor's.
        HStack(alignment: .center, spacing: 8 * scale) {
            Image(systemName: multiSelect ? (picked ? "checkmark.square.fill" : "square")
                                          : (picked ? "checkmark.circle.fill" : "circle"))
                .font(.system(size: 12 * scale, weight: .medium))
                .foregroundColor(picked ? accentColor : NotchPalette.ink.opacity(0.4))
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(option.label)
                    .font(.system(size: 11.5 * scale, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                if !option.description.isEmpty {
                    Text(option.description)
                        .font(.system(size: 10.5 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12 * scale)
        .padding(.vertical, 8 * scale)
        .notchPiece(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous),
                    fill: picked ? accentColor.opacity(0.2) : NotchPalette.ink.opacity(0.06),
                    tint: picked ? accentColor.opacity(0.3) : nil, slab: true)
        .overlay(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
            .stroke(picked ? accentColor.opacity(0.7) : .clear, lineWidth: 1.2))
        .contentShape(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous))
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private func pick(_ option: Int, in question: Int, multiSelect: Bool) {
        if multiSelect {
            draft.picks[question, default: []].formSymmetricDifference([option])
            return
        }
        // A second tap while the first pick is showing does nothing.
        guard !advancing else { return }
        draft.picks[question] = [option]
        advancing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            advancing = false
            if question < questions.count - 1 {
                draft.step = question + 1
            } else {
                submit()
            }
        }
    }

    private func submit() {
        guard canSend, let onSubmit else { return }
        var answers: [String: Any] = [:]
        for (index, question) in questions.enumerated() {
            // The typed answer last, after the options picked with it.
            let labels = (draft.picks[index] ?? []).sorted { $0 == QuestionDraft.custom ? false : $1 == QuestionDraft.custom ? true : $0 < $1 }
                .map { $0 == QuestionDraft.custom ? draft.customText[index] ?? "" : question.options[$0].label }
            answers[question.question] = question.multiSelect ? labels : labels.first
        }
        onSubmit(answers)
    }
}
