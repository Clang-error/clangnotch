import SwiftUI

struct SecuritySettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            PermissionsSection()
            Section {
                SettingToggle(L("실행된 명령 보안 감시", "Audit executed commands"),
                              L("승인 없이 실행된 위험 명령, 로그인, 에이전트 설정 변조, 보고 누락 시 보안 경고 드롭다운 표시.",
                                "Show a security alert dropdown for dangerous unapproved commands, config tampering, or omitted changes."),
                              isOn: $settings.enableSecurityAudit)
                    .settingsRow("securityAudit")
            } header: {
                Text(L("실행 감시", "Execution audit"))
            }
            Section {
                SettingToggle(L("위험 표시가 있는 명령도 허용", "Allow despite a danger sign"),
                              L("다운로드 스크립트 실행, 관리자 권한(sudo), 비밀 정보 접근 등 위험 표시 시에도 노치에서 허용 가능.",
                                "Allow from the notch even when it flags a downloaded script, administrator rights (sudo) or secrets."),
                              isOn: $settings.permissionAllowFlagged)
                    .settingsRow("allowFlagged")
                SettingToggle(L("긴 명령도 펼치지 않고 허용", "Allow long commands without opening them"),
                              L("3줄 또는 180자 초과 명령을 전체 보기 확인 없이 허용 가능.",
                                "Allow a command longer than 3 lines or 180 characters without reading it to the end in Show all."),
                              isOn: $settings.permissionAllowUnread)
                    .settingsRow("allowUnread")
            } header: {
                Text(L("노치에서 허용", "Allowing from the notch"))
            } footer: {
                Text(L("기본 설정에서는 위험 표시가 있는 명령은 터미널에서만 허용. 잘린 명령은 전체 보기에서 끝까지 확인한 뒤 노치에서 허용 가능, 전체 보기에 다 담기지 않으면 터미널에서 허용. 위 옵션 사용 시 명령 실행 결과는 사용자 책임.",
                       "By default a command with a danger sign is allowed only in the terminal. A command that doesn't show in full can be allowed from the notch once read to the end in Show all, or in the terminal when it's too long for Show all. What a command does after you turn these on is your own responsibility."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
