import SwiftUI

/// 활동 유형.
enum HistoryType: CaseIterable {
    case asked, finished, passed, started, failed, stopped

    var title: String {
        switch self {
        case .asked: L("승인·질문", "Approvals, Questions")
        case .finished: L("완료", "Done")
        case .passed: L("전달", "Passed On")
        case .started: L("시작", "Started")
        case .failed: L("오류", "Error")
        case .stopped: L("중단", "Stopped")
        }
    }

    var symbol: String {
        switch self {
        case .asked: "bubble.left.fill"
        case .finished: "checkmark.circle.fill"
        case .passed: "paperplane.fill"
        case .started: "play.fill"
        case .failed: "exclamationmark.circle.fill"
        case .stopped: "stop.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .asked: StatePalette.waiting
        case .finished: StatePalette.done
        case .passed: IconPalette.lamp
        case .started: Self.violet
        case .failed: StatePalette.danger
        case .stopped: Color.primary.opacity(0.6)
        }
    }

    private static let violet = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.71, green: 0.64, blue: 1, alpha: 1)
            : UIColor(red: 0.42, green: 0.32, blue: 0.82, alpha: 1)
    })
}

extension HistoryEntry {
    /// At a wide row's right: its type, or how a question or an approval stands.
    var mark: (title: String, symbol: String, color: Color) {
        guard type == .asked else { return (type.title, type.symbol, type.color) }
        return (approval == nil ? meaning : L("승인 대기", "Waiting"), symbol, tone.color)
    }
}

/// A title over its card, what goes with it at the right, or below where the text is too large.
struct HistoryHeading<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                name
                Spacer(minLength: 8)
                trailing
            }
            VStack(alignment: .leading, spacing: 4) {
                name
                trailing
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .padding(.bottom, 5)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(.headline).lineLimit(1)
            if let count {
                Text("\(count)")
                    .font(TextStep.title)
                    .monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.5))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension HistoryHeading where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

/// A month's days, Monday first: one with a record has a dot and can be picked.
struct HistoryCalendar: View {
    /// Its first day.
    let month: Date
    /// How much each day holds, by the day's start.
    let counts: [Date: Int]
    let picked: Date
    /// The picked day's week alone.
    var folded = false
    let pick: (Date) -> Void

    private static let cell: CGFloat = 32

    private var weeks: [[Date?]] {
        let calendar = Calendar.current
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let lead = (calendar.component(.weekday, from: month) + 5) % 7
        let days = [Date?](repeating: nil, count: lead) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: month) }
        let weeks = stride(from: 0, to: days.count, by: 7).map { start in
            (0..<7).map { start + $0 < days.count ? days[start + $0] : nil }
        }
        return folded ? weeks.filter { $0.contains(picked) } : weeks
    }

    var body: some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols, weeks = weeks
        VStack(spacing: 1) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { column in
                    Text(symbols[(column + 1) % 7])
                        .supportText()
                        .frame(maxWidth: .infinity, minHeight: 26)
                }
            }
            .accessibilityHidden(true)
            ForEach(weeks.indices, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        if let day = weeks[row][column] {
                            cell(day)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: Self.cell)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 9)
        .tile(cornerRadius: 21)
        // Seven columns hold no larger numbers.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func cell(_ day: Date) -> some View {
        let count = counts[day] ?? 0, isPicked = day == picked
        let number = Text("\(Calendar.current.component(.day, from: day))")
            .font(.subheadline.weight(isPicked ? .bold : .regular))
            .monospacedDigit()
            .foregroundStyle(isPicked ? Color(.systemBackground) : Color.primary.opacity(count > 0 ? 1 : 0.4))
            .background { if isPicked { Circle().fill(IconPalette.lamp).frame(width: 30, height: 30) } }
            .frame(maxWidth: .infinity)
            .frame(height: Self.cell)
            .overlay(alignment: .bottom) {
                if count > 0, !isPicked { Circle().fill(IconPalette.lamp).frame(width: 4, height: 4) }
            }
            .contentShape(Rectangle())
        return Group {
            if count > 0 {
                Button { pick(day) } label: { number }.buttonStyle(.plain)
            } else {
                number
            }
        }
        .accessibilityLabel(Text(day, format: .dateTime.month(.wide).day().weekday(.wide)))
        .accessibilityValue(count > 0 ? L("기록 \(count)건", "History: \(count)") : L("받은 기록 없음", "No history received"))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityHidden(count == 0 && !isPicked)
    }
}

/// Every type with how much of it the day holds; the picked one leaves the others out.
struct HistoryTypes: View {
    /// Only of the types with any: the Mac cuts older events and an older Mac sends just finishes, so none isn't 0.
    let counts: [HistoryType: Int]
    /// nil: all of them.
    @Binding var picked: HistoryType?

    var body: some View {
        // 중단 has a row only on a day with one.
        let types = HistoryType.allCases.filter { $0 != .stopped || counts[$0] != nil || picked == $0 }
        VStack(spacing: 0) {
            row(nil, count: counts.isEmpty ? nil : counts.values.reduce(0, +))
            ForEach(types, id: \.self) { type in
                row(type, count: counts[type])
            }
        }
        .padding(6)
        .tile(cornerRadius: 21)
    }

    private func row(_ type: HistoryType?, count: Int?) -> some View {
        let isPicked = picked == type
        return Button { withAnimation(.smooth(duration: 0.25)) { picked = type } } label: {
            HStack(spacing: 8) {
                Image(systemName: type?.symbol ?? "list.bullet")
                    .foregroundStyle(type?.color ?? IconPalette.lamp)
                    .frame(minWidth: 20)
                    .accessibilityHidden(true)
                Text(type?.title ?? L("전체 활동", "All Activity"))
                    .foregroundStyle(isPicked ? IconPalette.lamp : Color.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let count {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background {
                if isPicked { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(IconPalette.lamp.opacity(0.16)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// The same choice where it is narrow, in one line that scrolls: only the types the day holds.
struct HistoryTypeChips: View {
    let counts: [HistoryType: Int]
    /// nil: all of them.
    @Binding var picked: HistoryType?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                chip(nil, count: counts.isEmpty ? nil : counts.values.reduce(0, +))
                ForEach(HistoryType.allCases.filter { counts[$0] != nil || picked == $0 }, id: \.self) { type in
                    chip(type, count: counts[type])
                }
            }
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
    }

    private func chip(_ type: HistoryType?, count: Int?) -> some View {
        let isPicked = picked == type
        return Button { withAnimation(.smooth(duration: 0.25)) { picked = type } } label: {
            HStack(spacing: 6) {
                Image(systemName: type?.symbol ?? "list.bullet")
                    .foregroundStyle(type?.color ?? IconPalette.lamp)
                    .accessibilityHidden(true)
                Text(type?.title ?? L("전체", "All")).foregroundStyle(isPicked ? IconPalette.lamp : Color.primary)
                if let count {
                    Text("\(count)").monospacedDigit().foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .font(TextStep.label)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background { if isPicked { Capsule().fill(IconPalette.lamp.opacity(0.16)) } }
            .tile(cornerRadius: 18)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
