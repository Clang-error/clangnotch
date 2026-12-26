import SwiftUI

extension View {
    /// While the Mac can't be reached: the card above, and this, its last reading, gray under it.
    /// `locks` for what only the Mac can do.
    func underLostCard(_ link: MacLink, locks: Bool = false, inset: CGFloat = 0) -> some View {
        modifier(UnderLostCard(link: link, locks: locks, inset: inset))
    }
}

private struct UnderLostCard: ViewModifier {
    let link: MacLink
    let locks: Bool
    let inset: CGFloat

    func body(content: Content) -> some View {
        let lost = link.reach == .lost
        VStack(alignment: .leading, spacing: 12) {
            if lost {
                LostCard(link: link)
                    .padding(.horizontal, inset)
                    .transition(.opacity)
            }
            content
                .saturation(lost ? 0 : 1)
                .opacity(lost ? 0.42 : 1)
                .disabled(lost && locks)
        }
        .animation(.smooth(duration: 0.3), value: lost)
    }
}

private struct LostCard: View {
    let link: MacLink
    @State private var trying = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        HStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.title3.weight(.semibold))
                .foregroundStyle(StateInk.danger)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("맥과 연결 끊김", "Mac disconnected")).font(TextStep.title)
                if let last = link.fetchedAt {
                    TimelineView(.periodic(from: .now, by: 10)) { context in
                        Text(Self.text(last, now: context.date)).supportText().monospacedDigit()
                    }
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button {
                trying = true
                Task {
                    await link.refresh()
                    trying = false
                }
            } label: {
                Text(L("다시 연결", "Reconnect"))
                    .font(TextStep.toggle)
                    .fixedSize()
                    .opacity(trying ? 0 : 1)
                    .overlay { if trying { ProgressView().controlSize(.small) } }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(Capsule().fill(Color.primary.opacity(0.12)))
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(trying)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
        .background(shape.fill(StatePalette.danger.opacity(0.16)))
        .tile()
        .overlay(shape.strokeBorder(StatePalette.danger.opacity(0.55), lineWidth: 1))
    }

    private static func text(_ last: Date, now: Date) -> String {
        let time = Calendar.current.isDate(last, inSameDayAs: now)
            ? last.formatted(date: .omitted, time: .shortened)
            : last.formatted(.dateTime.month().day().hour().minute())
        let ago = Pace.duration(now.timeIntervalSince(last))
        return L("마지막 연결 \(time), \(ago) 전", "Last connected \(time), \(ago) ago")
    }
}
