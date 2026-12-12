import SwiftUI

struct SpeedTestView: View {
    @ObservedObject var manager: SpeedTestManager
    @ObservedObject private var network = NetworkInfoManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.notchTabCompact) private var compact
    @Namespace private var networkSpot

    private let failed = Color(red: 0.95, green: 0.35, blue: 0.35)

    private var dialValue: Double? {
        switch manager.phase {
        // 0 means "no trustworthy live figure yet" (an upload stays quiet while its socket buffer fills).
        case .download, .upload: return manager.liveMbps > 0 ? manager.liveMbps : nil
        case .finished: return manager.downloadMbps
        case .ping: return nil
        case .idle, .failed: return nil
        }
    }

    private var statusText: String {
        switch manager.phase {
        case .idle:     return L("측정 대기", "Tap Test to measure")
        case .ping:     return L("지연 시간 측정 중…", "Measuring latency…")
        case .download: return L("다운로드 중…", "Downloading…")
        case .upload:   return L("업로드 중…", "Uploading…")
        case .finished: return L("완료", "Done")
        case .failed:   return manager.errorMessage ?? L("실패", "Failed")
        }
    }

    var body: some View {
        ScrollView(.vertical) {
            content
        }
        .scrollIndicators(.never)
        .notchTabScroll()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: network.name) { manager.findServer() }
        .task {
            // Also detects leaving the hotspot while the Speed tab stays open.
            while !Task.isCancelled {
                network.refresh()
                // Notices a hotspot added to the list since the last network change.
                TetherAppUsage.shared.check()
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private var verdict: SpeedVerdict? {
        manager.isRunning ? nil : SpeedVerdict(download: manager.downloadMbps, upload: manager.uploadMbps, ping: manager.latencyMs)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            hero
            if let verdict { uses(verdict) }
            if settings.enableTWorld, settings.isTetherHotspot(network.ssid) {
                TWorldUsageView(tiled: true)
            } else if DemoMode.isActive && DemoMode.scene == .tether {
                TWorldUsageView(tiled: true)
            }
            if let usageNetwork = TetherAppUsage.network(ssid: network.ssid) {
                TetherAppUsageView(network: usageNetwork)
            }
        }
        .padding(.horizontal, 1)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }

    /// Before a test: nothing measured, nothing running. The readings' place then names the
    /// network and the server; once a test starts the network moves up to its usual spot, and the
    /// server comes back under the readings when it ends.
    private var waiting: Bool {
        manager.phase == .idle && manager.downloadMbps == nil && manager.uploadMbps == nil
    }

    /// The gauge on the left; the network, the three readings and the button on the right.
    private var hero: some View {
        HStack(spacing: 12) {
            gauge
            VStack(alignment: .leading, spacing: 0) {
                if waiting {
                    // Before a test the readings' place names the network and the server.
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                        networkRow(large: true)
                        if let server = manager.server {
                            serverLine(server)
                        }
                    }
                } else {
                    networkRow(large: false)
                        .padding(.top, compact ? 4 : 8)
                    HStack(alignment: .top, spacing: 8) {
                        metric(L("다운로드", "Download"), icon: "arrow.down",
                               value: manager.downloadMbps.map(SpeedFormat.mbps),
                               unit: "Mbps", active: manager.phase == .download)
                        metric(L("업로드", "Upload"), icon: "arrow.up",
                               value: manager.uploadMbps.map(SpeedFormat.mbps),
                               unit: "Mbps", active: manager.phase == .upload)
                        metric(L("핑", "Ping"), icon: "dot.radiowaves.left.and.right",
                               value: manager.latencyMs.map { String(format: "%.0f", $0) },
                               unit: "ms", active: manager.phase == .ping)
                    }
                    .padding(.top, compact ? 10 : 20)
                    .transition(.opacity)
                    if let server = manager.server, !manager.isRunning {
                        serverLine(server)
                            .padding(.top, compact ? 6 : 12)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    footnote
                    Spacer(minLength: 0)
                    actionButton
                }
                .padding(.bottom, compact ? 2 : 6)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .padding(.vertical, 10)
        .frame(height: compact ? 150 : 198)
        .notchTile(cornerRadius: 20)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: waiting)
    }

    private var gaugeTitle: String {
        switch manager.phase {
        case .ping: return L("핑", "Ping")
        case .upload: return L("업로드", "Upload")
        default: return L("다운로드", "Download")
        }
    }

    /// Five steps around an open ring, one per verdict; lit up to the reading. While measuring the
    /// steps follow the live figure in the ink; the result's own colour comes once it's done.
    private var gauge: some View {
        let size: CGFloat = compact ? 138 : 178
        let value = dialValue
        let tone = verdict?.tone ?? NotchPalette.ink
        return ZStack {
            SpeedGaugeArc(lit: value.map(SpeedVerdict.step) ?? 0, tone: tone, lineWidth: compact ? 7 : 9)
                .padding(compact ? 6 : 8)
            gaugeReading(value: value, tone: tone)
        }
        .frame(width: size + 6, height: size)
        .animation(.smooth(duration: 0.3), value: value)
    }

    private func gaugeReading(value: Double?, tone: Color) -> some View {
        VStack(spacing: 0) {
            Label(gaugeTitle, systemImage: manager.phase == .upload ? "arrow.up" : "arrow.down")
                .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
            Text(value.map(SpeedFormat.mbps) ?? "–")
                .font(.system(size: compact ? 34 : 46, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundColor(NotchPalette.ink.opacity(value == nil ? 0.3 : 1))
                .padding(.top, compact ? 4 : 8)
            Text("Mbps")
                .font(.system(size: compact ? 11 : 12.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.64))
                .padding(.top, 2)
            Text(verdict?.headline ?? " ")
                .font(.system(size: compact ? 12 : 13.5, weight: .semibold))
                .foregroundColor(tone)
                .padding(.top, compact ? 6 : 14)
        }
        .padding(.horizontal, 24)
        .padding(.top, compact ? 10 : 14)
    }

    private func serverLine(_ server: String) -> some View {
        Text(L("Cloudflare \(server) 서버", "Cloudflare \(server) server"))
            .font(.system(size: compact ? 11 : 12, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(0.5))
            .lineLimit(1)
            .transition(.opacity)
    }

    /// Large in the readings' place before a test, small on top of the right side after; one view that moves.
    private func networkRow(large: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "wifi")
                    .font(.system(size: large ? 15 : 11, weight: .semibold))
                Text(network.name)
                    .font(.system(size: large ? (compact ? 16 : 19) : 13, weight: large ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(large ? 0.6 : 0.8)
            }
            .foregroundColor(NotchPalette.ink.opacity(large ? 0.92 : 0.64))
            .matchedGeometryEffect(id: "network", in: networkSpot)
            if network.ssidBlocked {
                // macOS only reveals the SSID with Location Services.
                Button { network.requestAccess() } label: {
                    Text(L("네트워크 이름을 보려면 위치 권한 필요", "Allow Location Services to see the network name"))
                        .font(.system(size: 10.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .lineLimit(2)
                        .underline()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func metric(_ title: String, icon: String, value: String?, unit: String, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(active ? 1 : 0.6))
                .lineLimit(1)
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(value ?? "–")
                    .font(.system(size: compact ? 20 : 24, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: value)
                    .foregroundColor(NotchPalette.ink.opacity(value == nil ? 0.3 : 1))
                if value != nil {
                    Text(unit)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// When it was measured, or what it is doing, or why it failed.
    @ViewBuilder
    private var footnote: some View {
        if manager.isRunning || manager.phase == .failed {
            Text(statusText)
                .font(.system(size: 12))
                .foregroundColor(manager.phase == .failed ? failed : NotchPalette.ink.opacity(0.6))
                .lineLimit(2)
        } else if let finishedAt = manager.finishedAt {
            Text(L("\(Self.ago(finishedAt)) 측정", "Measured \(Self.ago(finishedAt))"))
                .font(.system(size: 12))
                .foregroundColor(NotchPalette.ink.opacity(0.44))
                .lineLimit(1)
        }
    }

    private static func ago(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        switch seconds {
        case ..<60:    return L("방금", "just now")
        case ..<3600:  return L("\(seconds / 60)분 전", "\(seconds / 60)m ago")
        case ..<86400: return L("\(seconds / 3600)시간 전", "\(seconds / 3600)h ago")
        default:       return L("\(seconds / 86400)일 전", "\(seconds / 86400)d ago")
        }
    }

    private func uses(_ verdict: SpeedVerdict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("가능한 용도", "Good for"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.78))
                .padding(.leading, 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(verdict.capabilities) { capability in
                    HStack(spacing: 6) {
                        Image(systemName: capability.ok ? "checkmark" : "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(capability.ok ? .green : NotchPalette.ink.opacity(0.3))
                            .frame(width: 11)
                        Text(capability.name)
                            .font(.system(size: 12))
                            .foregroundColor(NotchPalette.ink.opacity(capability.ok ? 0.92 : 0.45))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 6)
                    .frame(height: 26)
                    .background(NotchPalette.ink.opacity(0.07), in: Capsule())
                    .overlay(Capsule().strokeBorder(NotchPalette.ink.opacity(0.1), lineWidth: 0.5))
                }
            }
        }
    }

    private var actionButton: some View {
        let running = manager.isRunning
        return Button {
            if running { manager.cancel() } else { manager.start() }
        } label: {
            Text(running ? L("취소", "Cancel") : L("측정", "Test"))
                .font(.system(size: 13.5, weight: .semibold))
                .padding(.horizontal, 24)
                .frame(height: 32)
                .notchActionPill(prominent: !running)
        }
        .buttonStyle(.plain)
    }
}

/// An open ring (the gap at the bottom) cut into five steps. The gap between steps is measured
/// along the ring so the round ends never touch, whatever the size.
private struct SpeedGaugeArc: View {
    let lit: Int
    let tone: Color
    let lineWidth: CGFloat

    private static let sweep = 237.0

    var body: some View {
        GeometryReader { geometry in
            let radius = max(1, min(geometry.size.width, geometry.size.height) / 2 - lineWidth / 2)
            // The round ends reach half a line past each step; 5 pt of track shows between them.
            let gap = Double((lineWidth + 5) / radius) * 180 / .pi
            let step = (Self.sweep - gap * 4) / 5
            ZStack {
                ForEach(0..<5) { index in
                    let start = (step + gap) * Double(index)
                    Circle()
                        .inset(by: lineWidth / 2)
                        .trim(from: start / 360, to: (start + step) / 360)
                        .stroke(index < lit ? tone : NotchPalette.ink.opacity(0.12),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                }
            }
            .rotationEffect(.degrees(90 + (360 - Self.sweep) / 2))
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.smooth(duration: 0.3), value: lit)
    }
}

// MARK: - Closed-notch dropdown

/// The middle sits behind the physical notch, so nothing readable goes there.
struct SpeedPeekHeader: View {
    @ObservedObject var manager: SpeedTestManager
    @ObservedObject private var network = NetworkInfoManager.shared

    private var verdict: SpeedVerdict? {
        SpeedVerdict(download: manager.downloadMbps, upload: manager.uploadMbps, ping: manager.latencyMs)
    }

    private var label: String {
        switch manager.phase {
        case .idle:     return L("속도", "Speed")
        case .ping:     return L("핑", "Ping")
        case .download: return L("다운로드", "Download")
        case .upload:   return L("업로드", "Upload")
        case .finished: return verdict?.headline ?? L("완료", "Done")
        case .failed:   return L("실패", "Failed")
        }
    }

    private var labelColor: Color {
        manager.phase == .finished ? (verdict?.tone ?? NotchPalette.ink.opacity(0.8)) : NotchPalette.ink.opacity(0.8)
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "speedometer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(labelColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            // 4: at 12 "Download" (54 pt after a 14 pt icon) ends 2.5 pt inside the physical notch.
            .padding(.leading, 4)

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: "wifi")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.35))
                Text(network.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: 90, alignment: .trailing)
            .padding(.trailing, 14)
        }
    }
}

struct SpeedPeekContent: View {
    @ObservedObject var manager: SpeedTestManager

    var body: some View {
        let live = manager.liveMbps > 0 ? SpeedFormat.mbps(manager.liveMbps) : nil
        HStack(spacing: 0) {
            peekMetric(
                L("핑", "Ping"), "ms",
                value: manager.latencyMs.map { String(format: "%.0f", $0) } ?? (manager.phase == .ping ? "…" : nil),
                active: manager.phase == .ping
            )
            peekMetric(
                L("다운로드", "Down"), "Mbps",
                value: manager.phase == .download ? live : manager.downloadMbps.map(SpeedFormat.mbps),
                active: manager.phase == .download
            )
            peekMetric(
                L("업로드", "Up"), "Mbps",
                value: manager.phase == .upload ? live : manager.uploadMbps.map(SpeedFormat.mbps),
                active: manager.phase == .upload
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func peekMetric(_ title: String, _ unit: String, value: String?, active: Bool) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(active ? NotchPalette.ink : NotchPalette.ink.opacity(0.5))
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                Text(value ?? "—")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .monospacedDigit()
                Text(unit)
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Thresholds follow the services' published requirements (Netflix HD 5 Mbps / 4K 25, Zoom HD
/// calls ~3.8 down and 3 up, and the sub-80 ms round trip competitive games need).
struct SpeedVerdict {
    struct Capability: Identifiable {
        let name: String
        let ok: Bool
        var id: String { name }
    }

    let headline: String
    let tone: Color
    let capabilities: [Capability]

    /// How many of the gauge's five steps a reading lights, on the same lines as the headline.
    static func step(_ mbps: Double) -> Int {
        switch mbps {
        case 100...: return 5
        case 50..<100: return 4
        case 25..<50: return 3
        case 10..<25: return 2
        case 0.01..<10: return 1
        default: return 0
        }
    }

    init?(download: Double?, upload: Double?, ping: Double?) {
        guard let download else { return nil }
        let up = upload ?? 0
        // A missing ping reading shouldn't pass the latency-sensitive checks.
        let latency = ping ?? .greatestFiniteMagnitude

        switch download {
        case 100...:
            headline = L("매우 빠름", "Excellent")
            tone = .green
        case 50..<100:
            headline = L("빠름", "Great")
            tone = .green
        case 25..<50:
            headline = L("양호", "Good")
            tone = Color(red: 0.6, green: 0.85, blue: 0.4)
        case 10..<25:
            headline = L("보통", "Fair")
            tone = Color(red: 1.0, green: 0.78, blue: 0.3)
        default:
            headline = L("느림", "Slow")
            tone = Color(red: 0.95, green: 0.35, blue: 0.35)
        }

        capabilities = [
            Capability(name: L("웹, 이메일", "Web & email"), ok: download >= 1),
            Capability(name: L("음악 스트리밍", "Music streaming"), ok: download >= 2),
            Capability(name: L("영상 통화", "Video calls"), ok: download >= 4 && up >= 3 && latency <= 200),
            Capability(name: L("HD 스트리밍", "HD streaming"), ok: download >= 8),
            Capability(name: L("4K 스트리밍", "4K streaming"), ok: download >= 25),
            Capability(name: L("온라인 게임", "Online gaming"), ok: download >= 5 && latency <= 80),
        ]
    }
}

enum SpeedFormat {
    /// Sub-10 readings need the extra digit; past 100 the decimal is just noise.
    static func mbps(_ value: Double) -> String {
        if value >= 100 { return String(format: "%.0f", value) }
        if value >= 10 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }
}
