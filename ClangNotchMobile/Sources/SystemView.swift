import SwiftUI

/// The 시스템 tab: the Mac's load, what may be changed on it, its busiest processes and the batteries.
struct SystemView: View {
    let link: MacLink
    @State private var ending: MobileProcess?
    @State private var wide = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if link.reach != .lost, let error = link.systemError {
                        Text(error)
                            .font(TextStep.body)
                            .foregroundStyle(StateInk.danger)
                            .frame(maxWidth: .infinity)
                    }
                    if let system = link.system {
                        if !system.alerts.isEmpty { AlertBanner(system: system) { ending = $0 } }
                        TelemetryGrid(system: system, charging: charging)
                        if wide {
                            if system.controlEnabled {
                                HStack(alignment: .top, spacing: 16) {
                                    ControlsSection(system: system, ends: system.caffeinate.expiresAt.map(link.onThisClock),
                                                    fillsHeight: true, control: control)
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                    ProcessesSection(system: system, fillsHeight: true) { ending = $0 }
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                batteries
                            } else {
                                HStack(alignment: .top, spacing: 16) {
                                    ProcessesSection(system: system) { ending = $0 }
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                    batteries
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                }
                                controlsOffNote
                            }
                        } else {
                            controls(system)
                            ProcessesSection(system: system) { ending = $0 }
                            batteries
                        }
                    } else {
                        if link.systemLoading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24) }
                        batteries
                    }
                    if link.systemError == nil {
                        FetchedLine(link: link, fetchedAt: \.systemFetchedAt)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .underLostCard(link, locks: true)
                .tabPage()
            }
            .onGeometryChange(for: Bool.self) { $0.size.width >= TwoColumns.width } action: { wide = $0 }
            .background { ScreenWash() }
            .navigationTitle(L("시스템", "System"))
            .navigationBarTitleDisplayMode(.inline)
            .tabToolbar(link: link)
            .refreshable { await Self.refresh(link) }
            .sheet(item: $ending) { EndProcessSheet(process: $0, control: control) }
        }
    }

    static func refresh(_ link: MacLink) async {
        await link.refreshSystem()
        if link.status?.features?.battery == true { await link.refreshBattery() }
    }

    private var charging: Bool { link.battery?.devices.first { $0.kind == .mac }?.charging == true }

    @ViewBuilder
    private func controls(_ system: MobileSystem) -> some View {
        if system.controlEnabled {
            ControlsSection(system: system, ends: system.caffeinate.expiresAt.map(link.onThisClock), control: control)
        } else {
            controlsOffNote
        }
    }

    private var controlsOffNote: some View {
        Text(L("맥 원격 제어 꺼짐 (맥 ClangNotch 설정 → 모바일)", "Mac control is off (ClangNotch Settings → Mobile on the Mac)"))
            .supportText()
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var batteries: some View {
        if let battery = link.battery {
            DesignSection(title: L("배터리", "Battery")) {
                BatteryDevices(battery: battery, pluggedIn: link.system?.pluggedIn ?? link.status?.power?.pluggedIn)
            }
        }
    }

    /// What went wrong; nil when the Mac did it.
    private func control(_ request: MobileMacControlRequest) async -> String? {
        guard let reply = await link.controlMac(request) else { return L("맥이 응답하지 않음.", "The Mac didn't answer.") }
        return reply.ok ? nil : reply.error ?? L("맥이 처리하지 못함.", "The Mac couldn't do it.")
    }
}

private enum Tone {
    case normal, waiting, danger

    var ink: Color {
        switch self {
        case .normal: .primary
        case .waiting: StateInk.waiting
        case .danger: StateInk.danger
        }
    }

    var bar: Color {
        switch self {
        case .normal: Color.primary.opacity(0.9)
        case .waiting: StatePalette.waiting
        case .danger: StatePalette.danger
        }
    }
}

private struct AlertBanner: View {
    let system: MobileSystem
    let end: (MobileProcess) -> Void

    var body: some View {
        let severe = system.alerts.contains(where: \.severe)
        let color = severe ? StatePalette.danger : StatePalette.waiting
        VStack(spacing: 0) {
            ForEach(system.alerts) { alert in
                if alert.id != system.alerts.first?.id { Hairline() }
                if let process = culprit(of: alert) {
                    Button { end(process) } label: { row(alert, opens: true) }
                        .buttonStyle(.plain)
                        .accessibilityHint(L("\(process.name) 종료", "End \(process.name)"))
                } else {
                    row(alert, opens: false)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(color.opacity(0.16)))
        .tile()
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(color.opacity(0.6), lineWidth: 1))
    }

    /// What to end for it: the largest process that may be.
    private func culprit(of alert: MobileSystemAlert) -> MobileProcess? {
        alert.kind == "memory" && system.controlEnabled ? system.topMemory.first(where: \.killable) : nil
    }

    private func row(_ alert: MobileSystemAlert, opens: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(alert.severe ? StateInk.danger : StateInk.waiting)
            VStack(alignment: .leading, spacing: 1) {
                Text(alert.title).font(TextStep.title)
                Text(alert.detail).bodyText().multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            if opens { Chevron() }
        }
        .tilePadding()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Load

/// Four tiles of the same lines: what it is and how it fares, the figure, a bar, a detail.
private struct TelemetryGrid: View {
    let system: MobileSystem
    let charging: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), spacing: 8) {
            cpu
            memory
            disk
            thermal
        }
    }

    private var columns: Int { textSize.isAccessibilitySize ? 1 : sizeClass == .regular ? 4 : 2 }

    private var cpu: some View {
        let used = system.cpu.usedPercent
        let (word, tone): (String, Tone) = used >= 95 ? (L("과부하", "Overloaded"), .danger)
            : used >= 80 ? (L("높음", "High"), .waiting) : (L("여유", "Easy"), .normal)
        let user = Int(system.cpu.userPercent.rounded()), kernel = Int(system.cpu.systemPercent.rounded())
        return TelemetryTile(symbol: "cpu", title: "CPU", badge: word, tone: tone, figure: "\(Int(used.rounded()))", unit: "%",
                             side: L("\(system.cpu.cores)코어", "\(system.cpu.cores) cores"),
                             detail: L("사용자 \(user)% · 시스템 \(kernel)%", "User \(user)% · System \(kernel)%")) {
            LimitBar(fraction: used / 100, color: tone.bar)
        }
    }

    private var memory: some View {
        let memory = system.memory
        let (word, tone): (String, Tone) = switch memory.pressure {
        case .nominal: (L("정상", "Normal"), .normal)
        case .warning: (L("주의", "High"), .waiting)
        case .critical: (L("위험", "Critical"), .danger)
        }
        let swap = SystemFormat.memory(memory.swapUsedBytes)
        return TelemetryTile(symbol: "memorychip", title: L("메모리", "Memory"), badge: word, tone: tone,
                             figure: SystemFormat.memory(memory.usedBytes), unit: "/ " + SystemFormat.memory(memory.totalBytes),
                             detail: memory.swapUsedBytes == 0 ? L("스왑 없음", "No swap") : L("스왑 \(swap)", "Swap \(swap)")) {
            LimitBar(fraction: SystemFormat.fraction(memory.usedBytes, of: memory.totalBytes), color: tone.bar)
        }
    }

    private var disk: some View {
        let disk = system.disk
        let (word, tone): (String, Tone) = switch system.alerts.first(where: { $0.kind == "disk" })?.severe {
        case nil: (L("충분", "Enough"), .normal)
        case false?: (L("부족", "Low"), .waiting)
        case true?: (L("부족", "Low"), .danger)
        }
        let used = SystemFormat.fraction(disk.totalBytes - min(disk.freeBytes, disk.totalBytes), of: disk.totalBytes)
        let whole = SystemFormat.storage(disk.totalBytes), percent = Int((used * 100).rounded())
        let known = disk.totalBytes > 0
        return TelemetryTile(symbol: "internaldrive", title: L("디스크", "Disk"), badge: known ? word : nil, tone: tone,
                             figure: known ? SystemFormat.storage(disk.freeBytes) : "-", unit: known ? L("여유", "free") : nil,
                             detail: known ? L("\(whole) 중 \(percent)% 사용", "\(percent)% of \(whole) used") : " ") {
            LimitBar(fraction: used, color: tone.bar)
        }
    }

    private var thermal: some View {
        let (word, tone, level): (String, Tone, Int) = switch system.thermal {
        case .nominal: (L("정상", "Normal"), .normal, 1)
        case .fair: (L("보통", "Fair"), .normal, 2)
        case .serious: (L("높음", "High"), .waiting, 3)
        case .critical: (L("심각", "Critical"), .danger, 4)
        }
        let figure: String, unit: String?, side: String?
        if let temp = system.temperatureCelsius {
            figure = "\(Int(temp.rounded()))"
            unit = "°C"
            side = system.powerWatts.map { String(format: "%.1f W", $0) }
        } else {
            figure = system.powerWatts.map { String(format: "%.1f", $0) } ?? "-"
            unit = system.powerWatts == nil ? nil : "W"
            side = nil
        }
        return TelemetryTile(symbol: "thermometer.medium", title: L("열 · 전력", "Heat · Power"), badge: word, tone: tone,
                             figure: figure, unit: unit, side: side, detail: power) {
            HStack(spacing: 3) {
                ForEach(1..<5) { step in
                    LimitBar(fraction: step <= level ? 1 : 0, color: tone.bar)
                }
            }
        }
    }

    /// "배터리 89% · 충전 중"; only the adapter on a Mac without a battery.
    private var power: String {
        let source = charging ? L("충전 중", "Charging") : system.pluggedIn == true ? L("전원 연결됨", "Plugged in") : nil
        let level = system.batteryPercent.map { L("배터리 \($0)%", "Battery \($0)%") }
        let parts = [level, source].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

private struct TelemetryTile<Bar: View>: View {
    let symbol: String
    let title: String
    let badge: String?
    let tone: Tone
    let figure: String
    let unit: String?
    var side: String?
    let detail: String
    @ViewBuilder let bar: Bar

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .fontWeight(.semibold)
                        .foregroundStyle(tone == .normal ? Color.support : tone.ink)
                }
            }
            .supportText()
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(figure)
                    .font(TextStep.figure)
                    .foregroundStyle(tone.ink)
                    .contentTransition(.numericText())
                if let unit { Text(unit).font(TextStep.toggle).foregroundStyle(Color.support) }
                Spacer(minLength: 0)
                if let side { Text(side).supportText() }
            }
            bar
            Text(detail).supportText()
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(cornerRadius: 18)
        .animation(.smooth, value: figure)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Controls

private struct ControlsSection: View {
    let system: MobileSystem
    /// When the Mac's timer runs out, by this device's clock.
    let ends: Date?
    var fillsHeight = false
    let control: (MobileMacControlRequest) async -> String?

    /// What was picked, shown until the Mac answers.
    @State private var pickedAwake: MobileCaffeinate.Mode?
    /// 타이머 was picked and its length isn't sent yet.
    @State private var settingTimer = false
    @State private var minutes = 60
    @State private var pickedEnergy: String?
    @State private var brightness: Double?
    @State private var queuedBrightness: Double?
    @State private var sendingBrightness = false
    @State private var draggingBrightness = false
    @State private var showsApps = false
    @State private var error: String?

    var body: some View {
        DesignSection(title: L("맥 제어", "Mac controls")) {
            VStack(alignment: .leading, spacing: 13) {
                keepAwake
                if system.canSetEnergyMode {
                    Hairline()
                    energyRow
                }
                if let level = system.brightness {
                    Hairline()
                    brightnessRow(level)
                }
                if let error {
                    Text(error).font(TextStep.body).foregroundStyle(StateInk.danger)
                }
            }
            .tilePadding()
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
            .tile()
        }
        .sheet(isPresented: $showsApps) { ExternalAppsSheet(apps: apps) }
    }

    // MARK: Keep awake

    private var apps: [String] { system.caffeinate.externalApps ?? [] }
    private var mode: MobileCaffeinate.Mode { pickedAwake ?? (settingTimer ? .timer : system.caffeinate.mode) }

    private var keepAwake: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L("잠자기 방지", "Keep awake")).font(TextStep.title)
                Spacer(minLength: 8)
                awakeStatus.supportText().monospacedDigit()
            }
            .lineLimit(1)
            if !apps.isEmpty { appsRow }
            ChoiceChips(options: Self.awakeOptions, selection: awake, fills: true)
            if pickedAwake == nil, system.caffeinate.lidSleeps == true {
                Text(L("뚜껑을 닫으면 잠자기, 맥에 헬퍼 설치 필요", "Sleeps with the lid closed, needs the helper on the Mac")).supportText()
            }
            if mode == .timer { timer }
        }
        .animation(.smooth(duration: 0.25), value: mode)
    }

    @ViewBuilder
    private var awakeStatus: some View {
        if pickedAwake != nil {
            ProgressView().controlSize(.mini)
        } else if settingTimer {
            Text(L("시작 전", "Not started"))
        } else {
            switch system.caffeinate.mode {
            case .off: EmptyView()
            case .always: Text(L("끌 때까지 유지", "Until turned off"))
            case .whileWorking: Text(L("작업이 끝나면 해제", "Until the work ends"))
            case .timer: if let ends { Countdown(end: ends) }
            }
        }
    }

    private var appsRow: some View {
        let more = apps.count > 1 ? L(" 외 \(apps.count - 1)개", " and \(apps.count - 1) more") : ""
        return Button { showsApps = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "cup.and.saucer.fill")
                Text(L("외부 앱 유지 중: \(apps[0])\(more)", "Kept awake by \(apps[0])\(more)"))
                Spacer(minLength: 4)
                Chevron()
            }
            .font(TextStep.body)
            .foregroundStyle(Color.primary.opacity(0.8))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static var awakeOptions: [(id: String, title: String)] {
        MobileCaffeinate.Mode.allCases.map { mode in
            let title = switch mode {
            case .off: L("끔", "Off")
            case .always: L("항상", "Always")
            case .whileWorking: L("작업 중", "Working")
            case .timer: L("타이머", "Timer")
            }
            return (mode.rawValue, title)
        }
    }

    private var awake: Binding<String> {
        Binding { mode.rawValue } set: { id in
            guard pickedAwake == nil, let picked = MobileCaffeinate.Mode(rawValue: id), picked != mode else { return }
            settingTimer = picked == .timer && system.caffeinate.mode != .timer
            if picked != system.caffeinate.mode, picked != .timer { keep(picked) }
        }
    }

    private func keep(_ picked: MobileCaffeinate.Mode) {
        pickedAwake = picked
        Task {
            error = await control(MobileMacControlRequest(action: .caffeinate, caffeinateMode: picked,
                                                          durationSeconds: picked == .timer ? minutes * 60 : nil))
            if error == nil { settingTimer = false }
            pickedAwake = nil
        }
    }

    private static let timerRange = 30...1_440

    private var timer: some View {
        VStack(spacing: 10) {
            ChoiceChips(options: [30, 60, 120, 240].map { (String($0), Self.length($0)) },
                        selection: Binding { String(minutes) } set: { minutes = Int($0) ?? minutes }, fills: true)
            HStack(spacing: 8) {
                step(-15)
                VStack(spacing: 1) {
                    Text(Self.length(minutes)).font(TextStep.figure).contentTransition(.numericText())
                    TimelineView(.everyMinute) { context in
                        let end = context.date.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened)
                        Text(L("\(end)까지", "until \(end)")).supportText()
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                step(15)
            }
            Button { keep(.timer) } label: {
                Text(system.caffeinate.mode == .timer ? L("시간 변경", "Change time") : L("시작", "Start"))
                    .font(TextStep.title)
                    .foregroundStyle(Color(.systemBackground))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Capsule().fill(Color.primary.opacity(0.92)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .disabled(pickedAwake != nil)
        .opacity(pickedAwake == nil ? 1 : 0.5)
    }

    private func step(_ change: Int) -> some View {
        let next = minutes + change, allowed = Self.timerRange.contains(next)
        return Button { withAnimation(.smooth(duration: 0.2)) { minutes = next } } label: {
            Text(change < 0 ? L("−15분", "−15m") : L("+15분", "+15m"))
                .font(TextStep.title)
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .glassCapsule()
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .opacity(allowed ? 1 : 0.4)
    }

    /// "30분", "1시간", "1시간 15분".
    private static func length(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        return [hours > 0 ? L("\(hours)시간", "\(hours)h") : nil, rest > 0 ? L("\(rest)분", "\(rest)m") : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    // MARK: Energy mode

    private var energyRow: some View {
        let name = Text(L("에너지 모드", "Energy mode")).font(TextStep.title)
        let chips = ChoiceChips(options: energyOptions, selection: energy)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                name.fixedSize()
                Spacer(minLength: 8)
                chips
            }
            VStack(alignment: .leading, spacing: 8) {
                name
                chips
            }
        }
    }

    private var energyOptions: [(id: String, title: String)] {
        [("lowPower", L("저전력", "Low Power")), ("automatic", L("자동", "Auto"))]
            + (system.supportsHighPower == true ? [("highPower", L("고성능", "High Power"))] : [])
    }

    private var energy: Binding<String> {
        Binding { pickedEnergy ?? system.energyMode ?? "" } set: { id in
            guard pickedEnergy == nil, id != system.energyMode else { return }
            pickedEnergy = id
            Task {
                error = await control(MobileMacControlRequest(action: .energyMode, energyMode: id))
                pickedEnergy = nil
            }
        }
    }

    // MARK: Brightness

    private func brightnessRow(_ level: Double) -> some View {
        let shown = brightness ?? level
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("디스플레이 밝기", "Display brightness")).font(TextStep.title)
                Spacer(minLength: 8)
                Text("\(Int((shown * 100).rounded()))%").supportText().monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(value: Binding { shown } set: { new in
                brightness = new
                sendBrightness(new)
            }, in: 0...1) {
                Text(L("디스플레이 밝기", "Display brightness"))
            } minimumValueLabel: {
                Image(systemName: "sun.min.fill").foregroundStyle(Color.support)
            } maximumValueLabel: {
                Image(systemName: "sun.max.fill").foregroundStyle(Color.support)
            } onEditingChanged: { editing in
                draggingBrightness = editing
                if !editing, !sendingBrightness { brightness = nil }
            }
            .tint(Color.primary.opacity(0.8))
        }
    }

    /// One at a time and only the newest, so an older level never lands after a newer one.
    private func sendBrightness(_ level: Double) {
        queuedBrightness = level
        guard !sendingBrightness else { return }
        sendingBrightness = true
        Task {
            while queuedBrightness != nil {
                try? await Task.sleep(for: .milliseconds(150))
                guard let next = queuedBrightness else { break }
                queuedBrightness = nil
                error = await control(MobileMacControlRequest(action: .brightness, brightness: next))
            }
            sendingBrightness = false
            if !draggingBrightness { brightness = nil }
        }
    }
}

/// The apps that keep the Mac awake on their own.
private struct ExternalAppsSheet: View {
    let apps: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(spacing: 0) {
                        ForEach(Array(apps.enumerated()), id: \.offset) { index, app in
                            if index > 0 { Hairline() }
                            Text(app)
                                .font(TextStep.title)
                                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 14)
                    .tile()
                    Text(L("외부 앱의 잠자기 방지는 그 앱에서만 해제할 수 있음.", "Only the app itself can let the Mac sleep again."))
                        .supportText()
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background { ScreenWash() }
            .navigationTitle(L("잠자기를 막는 앱", "Apps Keeping the Mac Awake"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct Countdown: View {
    let end: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = end.timeIntervalSince(context.date)
            if left > 0 {
                let time = SystemFormat.countdown(left)
                Text(L("\(time) 남음", "\(time) left")).supportText().monospacedDigit()
            }
        }
    }
}

// MARK: - Processes

private struct ProcessesSection: View {
    let system: MobileSystem
    var fillsHeight = false
    let end: (MobileProcess) -> Void
    @State private var order = "cpu"

    var body: some View {
        DesignSection(title: L("상위 프로세스", "Top processes")) {
            Spacer(minLength: 8)
            ChoiceChips(options: [("cpu", "CPU"), ("memory", L("메모리", "Memory"))], selection: $order)
        } content: {
            let processes = (order == "cpu" ? system.topCPU : system.topMemory).prefix(5)
            VStack(spacing: 0) {
                ForEach(processes) { process in
                    if process.id != processes.first?.id { Hairline() }
                    if process.killable && system.controlEnabled {
                        Button { end(process) } label: { row(process, ends: true) }
                            .buttonStyle(.plain)
                            .accessibilityHint(L("프로세스 종료", "End process"))
                    } else {
                        row(process, ends: false)
                    }
                }
                if fillsHeight { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .top)
            .tile()
        }
    }

    private func row(_ process: MobileProcess, ends: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(process.name).font(TextStep.title).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "PID \(process.pid)").supportText().monospacedDigit()
            }
            Spacer(minLength: 6)
            Text(verbatim: String(format: "%.1f%%", process.cpuPercent))
                .font(TextStep.toggle)
                .foregroundStyle(order == "cpu" ? Color.primary : Color.support)
                .frame(minWidth: 50, alignment: .trailing)
            Text(SystemFormat.memory(process.memoryBytes))
                .font(TextStep.toggle)
                .foregroundStyle(order == "memory" ? Color.primary : Color.support)
                .frame(minWidth: 58, alignment: .trailing)
            Image(systemName: "chevron.right")
                .font(TextStep.toggle)
                .foregroundStyle(Color.support)
                .opacity(ends ? 1 : 0)
                .accessibilityHidden(true)
        }
        .monospacedDigit()
        .frame(minHeight: 48, maxHeight: fillsHeight ? 62 : nil)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Ends one process, after Face ID, Touch ID or the passcode.
private struct EndProcessSheet: View {
    let process: MobileProcess
    let control: (MobileMacControlRequest) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(process.name).font(.title3.weight(.semibold)).lineLimit(2)
                Text(verbatim: "PID \(process.pid), CPU \(String(format: "%.1f%%", process.cpuPercent)), \(SystemFormat.memory(process.memoryBytes))")
                    .supportText()
                    .monospacedDigit()
            }
            if let error {
                Text(error).font(TextStep.body).foregroundStyle(StateInk.danger)
            }
            VStack(spacing: 8) {
                button(L("종료", "End"), signal: "SIGTERM", force: false)
                button(L("강제 종료", "Force end"), signal: "SIGKILL", force: true)
            }
            .disabled(busy)
            Spacer(minLength: 4)
            Button(L("취소", "Cancel")) { dismiss() }
                .font(TextStep.title)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .frame(minWidth: 300, idealWidth: 380, maxWidth: .infinity)
        .presentationDetents([.height(255)])
        .fittedSheet()
        .presentationDragIndicator(.visible)
    }

    private func button(_ title: String, signal: String, force: Bool) -> some View {
        Button {
            Task { await end(title, force: force) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: OwnerCheck.symbol)
                Text(title)
                Text(verbatim: signal).supportText()
            }
            .font(TextStep.title)
            .foregroundStyle(force ? StateInk.danger : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .glassCapsule()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(busy ? 0.5 : 1)
    }

    private func end(_ title: String, force: Bool) async {
        busy = true
        defer { busy = false }
        guard await OwnerCheck.confirms("\(process.name) \(title)") else {
            error = L("본인 확인을 마치지 못함", "Couldn't confirm it's you")
            return
        }
        error = await control(MobileMacControlRequest(action: .killProcess, pid: process.pid, force: force, confirmed: true))
        if error == nil { dismiss() }
    }
}

private extension View {
    @ViewBuilder
    func fittedSheet() -> some View {
        if #available(iOS 18, *) {
            presentationSizing(.fitted)
        } else {
            self
        }
    }
}

// MARK: - Numbers

enum SystemFormat {
    /// 1,024 to the step, as macOS counts memory: "820 MB", "15.8 GB".
    static func memory(_ bytes: UInt64) -> String { scaled(Double(bytes), step: 1024) }

    /// 1,000 to the step, as macOS counts disks: "412 GB", "1 TB".
    static func storage(_ bytes: UInt64) -> String { scaled(Double(bytes), step: 1000) }

    /// "0 KB/s", "1.2 MB/s".
    static func rate(_ bytesPerSecond: Double) -> String { scaled(bytesPerSecond, step: 1000) + "/s" }

    /// "42:07", "2:59:59".
    static func countdown(_ seconds: TimeInterval) -> String {
        let left = Int(max(seconds, 0).rounded(.up))
        return left >= 3600 ? String(format: "%d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)
            : String(format: "%d:%02d", left / 60, left % 60)
    }

    static func fraction(_ part: UInt64, of whole: UInt64) -> Double {
        whole == 0 ? 0 : min(Double(part) / Double(whole), 1)
    }

    /// From KB up, with one decimal in GB and TB and under 10 MB.
    private static func scaled(_ bytes: Double, step: Double) -> String {
        guard bytes.isFinite, bytes > 0 else { return "0 KB" }
        var value = bytes / step
        var unit = 0
        let units = ["KB", "MB", "GB", "TB"]
        while unit < units.count - 1, value.rounded() >= step {
            value /= step
            unit += 1
        }
        let decimal = unit >= 2 && value < 100 || unit == 1 && value < 10
        let text = String(format: decimal ? "%.1f" : "%.0f", value)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " " + units[unit]
    }
}
