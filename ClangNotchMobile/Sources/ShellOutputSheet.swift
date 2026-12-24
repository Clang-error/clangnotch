import SwiftUI

/// A background shell's command and its last lines, asked again every two seconds while it runs.
struct ShellOutputSheet: View {
    let sessionID: String
    let shell: MobileShell
    let fetch: () async -> MobileShellOutput?
    /// nil where the Mac can't stop it.
    let stop: (() async -> Bool)?
    @State private var output: MobileShellOutput?
    @State private var confirming = false
    @State private var stopping = false
    @State private var refused = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    summary
                    if let lines = output?.lines, !lines.isEmpty { log(lines) }
                    if output?.running == true, let stop { stopButton(stop) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: PageLayout.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .background { ScreenWash() }
            .navigationTitle(shell.isMonitor ? "Monitor" : L("셸", "Shell"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: sessionID + "\n" + shell.id) { await follow() }
    }

    /// No answer says nothing about the shell: it is asked again.
    private func follow() async {
        while !Task.isCancelled {
            if let latest = await fetch(), !Task.isCancelled {
                if output != latest { output = latest }
                if !latest.running { return }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(output?.title ?? shell.title).font(TextStep.title).lineLimit(2)
                Spacer(minLength: 6)
                badge
            }
            if let command = output?.command, !command.isEmpty { pill(command) }
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
    }

    @ViewBuilder
    private var badge: some View {
        switch output?.running {
        case true?:
            HStack(spacing: 5) {
                Text(L("실행 중", "Running"))
                Text(shell.since, style: .timer).monospacedDigit()
            }
            .font(TextStep.toggle)
            .foregroundStyle(IconPalette.lamp)
            .modifier(Badge(color: IconPalette.lamp))
        case false?:
            Text(L("종료됨", "Ended"))
                .font(TextStep.toggle)
                .foregroundStyle(Color.support)
                .modifier(Badge(color: .primary))
        case nil:
            ProgressView().controlSize(.small)
        }
    }

    private struct Badge: ViewModifier {
        let color: Color

        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.opacity(0.14)))
                .fixedSize()
        }
    }

    private func pill(_ command: String) -> some View {
        CopyButton(text: command) { copied in
            HStack(spacing: 8) {
                Text(command)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(TextStep.support).foregroundStyle(Color.support)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(L("명령 복사", "Copy command"))
        .accessibilityValue(command)
    }

    private func log(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .textSelection(.enabled)
                    .padding(12)
                }
                .frame(minHeight: 120, maxHeight: 380)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: lines) { proxy.scrollTo("end", anchor: .bottom) }
            }
            CopyButton(text: lines.joined(separator: "\n")) { copied in
                Label(L("출력 복사", "Copy output"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(TextStep.support.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .touchArea()
            }
        }
        .tilePadding()
        .tile()
    }

    private func stopButton(_ stop: @escaping () async -> Bool) -> some View {
        Button(role: .destructive) { confirming = true } label: {
            HStack(spacing: 8) {
                if stopping { ProgressView() } else { Image(systemName: "stop.fill") }
                Text(L("중지", "Stop"))
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(StateInk.danger)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .glassCapsule()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(stopping)
        .alert(L("이 셸을 중지할까요?", "Stop this shell?"), isPresented: $confirming) {
            Button(L("중지", "Stop"), role: .destructive) {
                stopping = true
                Task {
                    refused = !(await stop())
                    stopping = false
                }
            }
            Button(L("취소", "Cancel"), role: .cancel) {}
        } message: {
            Text(output?.title ?? shell.title)
        }
        .alert(L("중지하지 못함", "Couldn't stop"), isPresented: $refused) {
            Button(L("확인", "OK"), role: .cancel) {}
        }
    }
}

/// Shows for a moment that it was copied.
private struct CopyButton<Content: View>: View {
    let text: String
    @ViewBuilder let label: (_ copied: Bool) -> Content
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copies += 1
        } label: { label(copied) }
            .buttonStyle(.plain)
            .task(id: copies) {
                guard copies > 0 else { return }
                copied = true
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copied = false }
            }
    }
}
