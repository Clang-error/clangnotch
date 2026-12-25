import SwiftUI

/// A dropdown's buttons with 답장 first: pressed, the message field takes its and the closing button's place.
struct ReplyRow<Closing: View>: View {
    let key: String
    let openTitle: String
    let openIcon: String
    /// 다시 시도 in place of 답장: sends the agent on without a field.
    var retries = false
    /// The closing buttons need the room.
    var hidesReply = false
    let onOpen: () -> Void
    let onTyping: (Bool) -> Void
    let onSent: () -> Void
    @ViewBuilder let closing: Closing
    @ObservedObject private var replies = SessionReplies.shared

    private var isOpen: Bool { replies.open == key }

    var body: some View {
        HStack(spacing: 8) {
            if isOpen {
                ReplyField(key: key, onSent: onSent)
                PeekBarButton(title: openTitle, icon: openIcon, height: 34, glass: true, action: onOpen)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                if !hidesReply, replies.ready.contains(key) { first }
                PeekBarButton(title: openTitle, icon: openIcon, height: 34, glass: true, action: onOpen)
                    .newHighlight(delay: 0.25)
                closing
            }
        }
        .animation(.easeOut(duration: 0.18), value: isOpen)
        .animation(.easeOut(duration: 0.18), value: replies.ready.contains(key))
        .task(id: key) { await replies.check(key) }
        .onChange(of: isOpen) { _, open in onTyping(open) }
    }

    @ViewBuilder
    private var first: some View {
        if retries {
            PeekBarButton(title: retryTitle, icon: "arrow.clockwise", height: 34, glass: true) {
                Task { if await replies.send(L("계속해 줘", "Continue"), to: key) { onSent() } }
            }
        } else {
            PeekBarButton(title: L("답장", "Reply"), icon: "arrowshape.turn.up.left", height: 34, glass: true) { replies.start(key) }
        }
    }

    private var retryTitle: String {
        switch replies.phases[key] {
        case .sending: L("전송 중", "Sending")
        case .sent: L("전송됨", "Sent")
        case .failed(let why): why
        case nil: L("다시 시도", "Try again")
        }
    }
}

struct ReplyField: View {
    let key: String
    let onSent: () -> Void
    @ObservedObject private var replies = SessionReplies.shared
    @Environment(\.notchTyping) private var notchTyping
    @State private var typingID = UUID()
    @FocusState private var focused: Bool

    private var text: Binding<String> {
        Binding(get: { replies.drafts[key] ?? "" }, set: { replies.drafts[key] = $0 })
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField(L("답장", "Reply"), text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(NotchPalette.ink)
                .focused($focused)
                .disabled(replies.phases[key] == .sending || replies.phases[key] == .sent)
                .onSubmit(send)
                .onExitCommand { replies.close() }
            if case .failed(let why) = replies.phases[key] {
                Text(why)
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.waiting)
                    .lineLimit(1)
                    .fixedSize()
            }
            Button(action: send) {
                Group {
                    switch replies.phases[key] {
                    case .sending: ProgressView().controlSize(.mini)
                    case .sent: Image(systemName: "checkmark").foregroundColor(NotchPalette.done)
                    default: Image(systemName: "arrow.up").foregroundColor(NotchPalette.ink.opacity(0.75))
                    }
                }
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .background(NotchPalette.ink.opacity(0.14), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("보내기", "Send"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: 34)
        .notchPiece(RoundedRectangle(cornerRadius: 11, style: .continuous), fill: NotchPalette.ink.opacity(0.08))
        .contentShape(Rectangle())
        .onTapGesture(perform: take)
        .onAppear { if replies.takesKeyboard { take() } }
        .onDisappear { notchTyping(false, typingID) }
    }

    private func take() {
        notchTyping(true, typingID)
        // Once the field is there.
        DispatchQueue.main.async { focused = true }
    }

    private func send() {
        Task { if await replies.send(text.wrappedValue, to: key) { onSent() } }
    }
}
