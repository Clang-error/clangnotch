import SwiftUI

/// 설정 › 권한: what the features that are on still need, each with 허용… and ✕. With none left,
/// every permission and where it stands.
struct PermissionsSettingsTab: View {
    @ObservedObject private var permissions = AppPermissions.shared

    var body: some View {
        Form {
            let pending = permissions.pending
            if pending.isEmpty {
                PermissionsSection()
            } else {
                Section {
                    ForEach(pending) { PermissionRow(kind: $0, style: .pending) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
    }
}

/// 개인정보와 보안's list: every permission, put away with ✕ or not.
struct PermissionsSection: View {
    @ObservedObject private var permissions = AppPermissions.shared

    var body: some View {
        Section {
            ForEach(AppPermissions.Kind.allCases) { PermissionRow(kind: $0, style: .status) }
        } header: {
            Text(L("권한", "Permissions"))
        }
        .onAppear { permissions.statusListAppeared() }
        .onDisappear { permissions.statusListDisappeared() }
    }
}

struct PermissionRow: View {
    enum Style {
        /// 허용… and ✕.
        case pending
        /// Where it stands, with a button while it isn't allowed.
        case status
        /// The tutorial's: a check once allowed.
        case tutorial
    }

    let kind: AppPermissions.Kind
    let style: Style
    @ObservedObject private var permissions = AppPermissions.shared

    var body: some View {
        let state = permissions.state(kind)
        HStack(spacing: 10) {
            SettingsIconTile(symbol: kind.symbol, tint: kind.tint, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(style == .tutorial ? 1 : 2)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 8)
            switch style {
            case .pending:
                Button(L("허용…", "Allow…")) { permissions.request(kind) }
                Button { permissions.dismiss(kind) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("목록에서 숨기기", "Hide from the list"))
            case .status:
                switch state {
                case .granted:
                    granted
                case .notAsked:
                    Button(L("허용…", "Allow…")) { permissions.request(kind) }
                case .denied, .requested:
                    Text(state == .denied ? L("거절됨", "Denied") : L("요청함", "Asked"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(L("시스템 설정 열기…", "Open System Settings…")) { permissions.openSystemSettings(kind) }
                }
            case .tutorial:
                switch state {
                case .granted:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .notAsked:
                    Button(L("허용", "Allow")) { permissions.request(kind) }
                case .denied, .requested:
                    Text(state == .denied ? L("거절됨", "Denied") : L("요청함", "Asked"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var granted: some View {
        Label(L("허용됨", "Allowed"), systemImage: "checkmark.circle.fill")
            .font(.callout)
            .foregroundStyle(.green)
    }
}
