import SwiftUI

struct TWorldUsageView: View {
    /// On its own tile, as in the Speed tab; the menu bar popover keeps the plain section.
    var tiled = false
    @ObservedObject private var session = TWorldSession.shared
    @State private var spinning = false
    /// Nothing publishes when the manual cooldown expires, so the view has to re-evaluate on its own.
    @State private var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(L("SKT 공유 데이터", "SKT shared data"), systemImage: "personalhotspot")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                Spacer()
                if session.requiresLogin {
                    Button(L("로그인", "Sign in")) { session.showLogin() }
                        .font(.system(size: 10, weight: .semibold))
                } else {
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(spinning ? 360 : 0))
                            .opacity(session.canRefresh ? 1 : 0.3)
                    }
                    .disabled(!session.canRefresh)
                    .help(refreshHelp)
                }
            }
            if let balance = session.balance {
                HStack(alignment: .firstTextBaseline) {
                    Text(L(String(format: "%.2f GB 남음", balance.remainingGB), String(format: "%.2f GB left", balance.remainingGB)))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(remainingColor(balance.remainingFraction))
                    Spacer(minLength: 4)
                    Text("/ \(balance.totalGB, specifier: "%.2f") GB")
                        .font(.system(size: 10.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
                // Drawn by hand: macOS ProgressView ignores .tint and paints the system accent.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(NotchPalette.ink.opacity(0.1))
                        Capsule()
                            .fill(remainingColor(balance.remainingFraction))
                            .frame(width: max(3, geo.size.width * balance.remainingFraction))
                    }
                }
                .frame(height: 4)
                HStack(spacing: 4) {
                    Text(L(String(format: "%.2f GB 사용", balance.usedGB), String(format: "%.2f GB used", balance.usedGB)))
                    Spacer()
                    Text(balance.fetchedAt, style: .time)
                    Text(session.nextAutoRefresh == nil ? L("조회", "checked") : L("조회,", "checked,"))
                    if let next = session.nextAutoRefresh {
                        Text(L("다음", "next"))
                        Text(next, style: .time)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
            } else if session.isRefreshing {
                Text(L("잔량 확인 중…", "Checking balance…")).font(.system(size: 10))
            }
            if let error = session.errorMessage {
                Text((session.balance == nil ? "" : L("이전 조회값 · ", "Last reading · ")) + error)
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .foregroundColor(NotchPalette.ink.opacity(0.92))
        .modifier(TWorldSection(tiled: tiled))
        .task {
            while !Task.isCancelled {
                await session.refresh()
                now = Date()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    /// The shared pool's size changes month to month, so warn by share left, not by GB.
    private func remainingColor(_ fraction: Double) -> Color {
        if fraction <= 0.2 { return NotchPalette.danger }
        return NotchPalette.ink.opacity(0.85)
    }

    private var refreshHelp: String {
        guard !session.canRefresh, let last = session.lastAttempt else { return L("지금 조회 (10분마다 자동)", "Check now (auto every 10 min)") }
        let wait = max(0, Int(180 - now.timeIntervalSince(last)))
        return L("수동 조회 3분 간격 (\(wait)초 남음)", "Manual checks every 3 min (\(wait)s left)")
    }

    private func refresh() {
        Task {
            withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { spinning = true }
            await session.refresh(force: true)
            // The query itself takes about half a second, too short to read as feedback.
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation(.linear(duration: 0.2)) { spinning = false }
        }
    }
}

struct TWorldSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var session = TWorldSession.shared
    @State private var loginID = ""
    @State private var password = ""

    var body: some View {
        Section {
            SettingToggle(L("사용", "Enabled"),
                          L("남은 공유 데이터를 Network 탭과 메뉴 막대 팝오버에 표시(10분마다 갱신). SKT 가입자 전용.",
                            "Shows the tethering share left in the Network tab and the menu bar popover (updated every 10 min). For SKT (Korea) subscribers."),
                          isOn: $settings.enableTWorld)
                .onChange(of: settings.enableTWorld) { _, _ in Task { await session.syncWithSettings() } }
                .settingsRow("tworld")
            if settings.enableTWorld {
                HStack {
                    TextField(L("T ID 아이디", "T ID username"), text: $loginID)
                    SecureField(L("비밀번호", "Password"), text: $password)
                    Button(L("저장", "Save")) {
                        Task {
                            await session.saveCredentials(id: loginID, password: password)
                            password = ""
                        }
                    }
                    .disabled(loginID.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || session.isRefreshing)
                }
                if session.hasCredentials {
                    Text(L("자동 로그인 저장. 세션 만료 시 T ID에 자동으로 로그인.", "Auto-login saved. Signs in to T ID again when the session expires."))
                        .font(.caption).foregroundColor(.secondary)
                }
                HStack {
                    Text(session.requiresLogin ? L("로그인 필요", "Login required") : L("저장된 로그인 사용", "Using saved login"))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(session.requiresLogin ? L("T world 로그인…", "Sign in to T world…") : L("다시 로그인…", "Sign in again…")) { session.showLogin() }
                    if !session.requiresLogin || session.balance != nil {
                        Button(L("연결 해제", "Disconnect")) { Task { await session.disconnect() } }
                            .disabled(session.isRefreshing)
                    }
                }
                if let error = session.errorMessage {
                    Text(error).font(.caption).foregroundColor(.orange)
                }
            }
        } header: {
            Text(L("SKT 공유 데이터", "SKT shared data"))
        }
        .task { await session.prepare() }
    }
}

/// The iPhone hotspots the Mac counts as tethering: the SKT balance, the tethering place alerts
/// and the data by app read them, so it is a section of its own whatever the carrier.
struct HotspotSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Section {
            HotspotSSIDList(settings: settings)
                .settingsRow("hotspotSSID")
            Text(L("목록에 있는 Wi-Fi(아이폰 개인용 핫스팟)에 연결하면 테더링으로 인식. 테더링 앱별 사용량, 테더링 장소 알림, SKT 공유 데이터에 사용.",
                   "On any Wi-Fi listed here (an iPhone's Personal Hotspot), the Mac counts as tethering. Used by data by app, the tethering place alerts and SKT shared data."))
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text(L("아이폰 핫스팟", "iPhone hotspot"))
        }
    }
}

/// Rows are `tworldHotspotSSID`'s lines as typed, blank ones too, so a field emptied to retype
/// stays put; `AppSettings.isTetherHotspot` skips the blanks.
private struct HotspotSSIDList: View {
    @ObservedObject var settings: AppSettings
    @FocusState private var focused: Int?

    private var lines: [String] { settings.tworldHotspotSSID.components(separatedBy: "\n") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    TextField("", text: line(index), prompt: Text("SSID"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($focused, equals: index)
                    if lines.count > 1 {
                        Button {
                            var list = lines
                            list.remove(at: index)
                            settings.tworldHotspotSSID = list.joined(separator: "\n")
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help(L("목록에서 빼기", "Remove from the list"))
                    }
                }
            }
            Button(L("SSID 추가", "Add SSID")) {
                settings.tworldHotspotSSID += "\n"
                focused = lines.count - 1
            }
            .disabled(lines.last?.isEmpty == true)
        }
    }

    /// A pasted line break would split the row.
    private func line(_ index: Int) -> Binding<String> {
        Binding(get: { index < lines.count ? lines[index] : "" },
                set: { value in
                    var list = lines
                    guard index < list.count else { return }
                    list[index] = value.replacingOccurrences(of: "\n", with: "")
                    settings.tworldHotspotSSID = list.joined(separator: "\n")
                })
    }
}

private struct TWorldSection: ViewModifier {
    let tiled: Bool

    func body(content: Content) -> some View {
        if tiled {
            content.padding(.horizontal, 12).padding(.vertical, 11).notchTile()
        } else {
            content.padding(.vertical, 12).notchCard()
        }
    }
}
