import SwiftUI

/// The notch's NEEDS YOU card: the question a session waits on, its agent's colour washing in
/// from the top left, answered here while the Mac can take a pick.
struct NeedsYouCard: View {
    let link: MacLink
    let session: MobileSession
    let question: MobileQuestion
    let opens: Bool
    let onDismiss: () -> Void
    @State private var sent = false
    private static let radius: CGFloat = 20

    var body: some View {
        let color = session.agent.color
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                AgentMark(agent: session.agent, size: 15)
                Text("NEEDS YOU")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(color)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                Text(session.title ?? session.project)
                    .font(.body.weight(.bold))
                    .lineLimit(1)
                if session.title != nil {
                    Text(session.project)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            QuestionPicker(question: question, accent: color, sent: $sent) { picks in
                guard await link.answer(session.id, question: question.id, picks: picks) else { return false }
                await link.refresh()
                return true
            }
            if opens {
                NavigationLink(value: TranscriptRoute(session: session.id)) {
                    HStack(spacing: 6) {
                        Image(systemName: "text.bubble")
                        Text(L("대화 보기", "Open conversation"))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color.opacity(0.12)))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(colors: [color.opacity(0.24), color.opacity(0.05), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        }
        .tile(cornerRadius: Self.radius)
    }
}
