import SwiftUI

/// 변경 파일 요약 카드: how many files a run of tools changed, then each file, then its diff.
struct ChangedFilesCard: View {
    let files: [TouchedFile]
    /// The keys of the run's tools, for the card itself.
    let run: Set<String>
    /// What is open: the card by `run`, a file by its `keys`.
    @Binding var opened: Set<String>

    var body: some View {
        let open = !opened.isDisjoint(with: run)
        VStack(alignment: .leading, spacing: 0) {
            Button { toggle(run) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus.forwardslash.minus").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(L("변경된 파일 \(files.count)개", files.count == 1 ? "1 file changed" : "\(files.count) files changed"))
                        .font(TextStep.label)
                        .lineLimit(1)
                    LineCounts(added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
                    Spacer(minLength: 0)
                    Turning(open: open)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(files) { file in
                    Hairline()
                    row(file)
                }
            }
        }
        .tile(cornerRadius: 16)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func row(_ file: TouchedFile) -> some View {
        let open = !opened.isDisjoint(with: file.keys)
        Button { toggle(file.keys) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.system(.footnote, design: .monospaced).weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if !file.folder.isEmpty { Text(file.folder).supportText().lineLimit(1).truncationMode(.head) }
                }
                Spacer(minLength: 6)
                LineCounts(added: file.added, removed: file.removed)
                if !file.lines.isEmpty { Turning(open: open) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(file.lines.isEmpty)
        if open, !file.lines.isEmpty { DiffView(file: file) }
    }

    private func toggle(_ keys: Set<String>) {
        withAnimation(.smooth(duration: 0.25)) {
            if opened.isDisjoint(with: keys) { opened.formUnion(keys) } else { opened.subtract(keys) }
        }
    }
}

private struct Turning: View {
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 180 : 0))
    }
}

/// "+12 -3".
private struct LineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 5) {
            Text("+\(added)").foregroundStyle(StateInk.done)
            Text("-\(removed)").foregroundStyle(StateInk.danger)
        }
        .font(.caption.weight(.semibold).monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("\(added)줄 추가, \(removed)줄 삭제", "\(added) added, \(removed) removed"))
    }
}

/// 코드 Diff 뷰: the lines as they were written, sideways where they are long.
private struct DiffView: View {
    let file: TouchedFile
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(file.lines.enumerated()), id: \.offset) { DiffLine(line: $1) }
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: width, alignment: .leading)
                .background { Color.primary.opacity(0.03) }
                .textSelection(.enabled)
            }
            .scrollIndicators(.never)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            if file.hidden > 0 {
                Text(L("\(file.hidden)줄 더 있음", file.hidden == 1 ? "1 more line" : "\(file.hidden) more lines"))
                    .supportText()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
        }
        .padding(.bottom, file.hidden > 0 ? 0 : 6)
    }
}

private struct DiffLine: View {
    let line: String

    var body: some View {
        if line.hasPrefix("@@") {
            Text(line == "@@" ? "⋯" : line).foregroundStyle(Color.support).modifier(DiffRow(tint: .primary.opacity(0.05)))
        } else {
            let added = line.hasPrefix("+"), removed = line.hasPrefix("-")
            HStack(spacing: 8) {
                Text(line.prefix(1)).foregroundStyle(added ? StateInk.done : StateInk.danger)
                Text(line.dropFirst().replacingOccurrences(of: "\t", with: "    "))
                    .foregroundStyle(added ? StateInk.done : removed ? StateInk.danger : Color.primary.opacity(0.7))
            }
            .modifier(DiffRow(tint: added ? StatePalette.done.opacity(0.14) : removed ? StatePalette.danger.opacity(0.14) : .clear))
        }
    }
}

private struct DiffRow: ViewModifier {
    let tint: Color

    func body(content: Content) -> some View {
        content
            .font(.system(.caption, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint)
    }
}
