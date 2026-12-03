import AppKit
import SwiftUI

struct PictureChoice<Value: Hashable, Tile: View>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @ViewBuilder let tile: (Value) -> Tile

    var body: some View {
        HStack(spacing: 14) {
            ForEach(options, id: \.value) { option in
                let selected = selection == option.value
                Button { selection = option.value } label: {
                    VStack(spacing: 6) {
                        tile(option.value)
                            .frame(width: 92, height: 60)
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(option.title)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

struct SettingToggle: View {
    let title: String
    let caption: String
    @Binding var isOn: Bool

    init(_ title: String, _ caption: String = "", isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct SecondsRow: View {
    let title: String
    @Binding var seconds: Int
    var range: ClosedRange<Int> = 2...60

    var body: some View {
        LabeledContent(title) {
            HStack(alignment: .center, spacing: 6) {
                TextField("", value: Binding(get: { seconds },
                                             set: { seconds = min(range.upperBound, max(range.lowerBound, $0)) }),
                          format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 46)
                Text(L("초", "s"))
                    .foregroundColor(.secondary)
                Stepper("", value: $seconds, in: range)
                    .labelsHidden()
            }
        }
    }
}
