import SwiftUI

/// A settings table of what each agent client supports: one ✓ or – per column.
struct SupportMatrixView: View {
    struct Row: Identifiable {
        let name: String
        let marks: [Bool]
        var id: String { name }
    }

    let columns: [String]
    let rows: [Row]

    var body: some View {
        Grid(alignment: .center, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text(L("클라이언트", "Client"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(columns, id: \.self) { Text($0) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            Divider()

            ForEach(rows) { row in
                GridRow {
                    Text(row.name)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(1)
                    ForEach(Array(row.marks.enumerated()), id: \.offset) { mark($0.element) }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func mark(_ supported: Bool) -> some View {
        Text(supported ? "✓" : "–")
            .font(.callout.weight(supported ? .semibold : .regular))
            .foregroundStyle(supported ? Color.primary : Color.secondary.opacity(0.45))
    }
}
