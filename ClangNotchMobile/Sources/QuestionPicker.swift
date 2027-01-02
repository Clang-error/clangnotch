import SwiftUI

/// A waiting question's parts and options, answered by a pick: a lone part that takes one sends on its
/// tap, several parts or one that takes several wait for 보내기. With `readOnly` (the
/// Mac can't take a pick now) the options only show.
struct QuestionPicker: View {
    let question: MobileQuestion
    let accent: Color
    @Binding var sent: Bool
    let send: ([[String]]) async -> Bool
    @State private var picks: [Int: [String]] = [:]
    @State private var sending = false
    @State private var refused = false

    private var readOnly: Bool { question.readOnly == true }
    private var answered: Int { question.parts.indices.count { !(picks[$0] ?? []).isEmpty } }
    private var complete: Bool { answered == question.parts.count }
    private var hasSend: Bool { question.parts.count > 1 || question.parts.contains(where: \.multiSelect) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(question.parts.enumerated()), id: \.offset) { index, part in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "questionmark.circle")
                        // Pressed for room, a stack cuts a text short instead of wrapping it.
                        Text(part.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(TextStep.title)
                    .foregroundStyle(accent)
                    ForEach(Array(part.options.enumerated()), id: \.offset) { number, option in
                        optionButton(option, number: number, part: index, multiSelect: part.multiSelect)
                    }
                }
            }
            if hasSend, !sent, !readOnly {
                Button { Task { await submit() } } label: {
                    Text(L("보내기", "Send") + (question.parts.count > 1 ? " \(answered)/\(question.parts.count)" : ""))
                        .font(TextStep.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .inkPill(complete && !sending)
                }
                .buttonStyle(.plain)
                .disabled(!complete || sending)
            }
            if refused {
                Text(L("보내지 못함.", "Couldn't send."))
                    .bodyText()
            }
        }
    }

    private func optionButton(_ option: MobileTranscriptItem.Option, number: Int, part: Int, multiSelect: Bool) -> some View {
        let picked = picks[part]?.contains(option.label) == true
        return Button { pick(option.label, part: part, multiSelect: multiSelect) } label: {
            HStack(spacing: 8) {
                if !readOnly {
                    Image(systemName: picked ? (multiSelect ? "checkmark.square.fill" : "checkmark.circle.fill")
                                             : (multiSelect ? "square" : "circle"))
                        .foregroundStyle(picked ? accent : Color.secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label).font(TextStep.body.weight(.semibold))
                    if let detail = option.detail {
                        Text(detail).supportText()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(picked ? accent.opacity(0.16) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(picked ? accent.opacity(0.7) : Color.primary.opacity(0.14), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(readOnly || sending || sent)
        .opacity(readOnly ? 0.6 : sent && !picked ? 0.5 : 1)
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
        guard !hasSend else { return }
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
