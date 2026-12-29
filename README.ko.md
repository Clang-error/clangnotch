<p align="center">
  <img src="assets/icon.png" width="128" alt="ClangNotch 아이콘">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  <a href="README.md">English</a> · 한국어 · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <strong>노치에서 에이전트 일하는 거 구경하실 분? 🗣️🗣️</strong><br>
  노치에서 Claude Code, Codex, Gemini에게 바로 답하고, 위험한 명령은 실행 전에 막고, 자리를 비워도 아이폰으로 이어서 일할 수 있습니다.
</p>

<p align="center">
  <a href="https://clang-error.github.io/clangnotch/"><strong>웹사이트</strong></a> · <a href="../../releases/latest"><strong>ClangNotch.dmg 받기</strong></a> · macOS 14.2 이상 · 무료 오픈소스(MIT) · Apple 공증
</p>

<p align="center">
  <img src="assets/hero-ko-1218.webp" width="100%" alt="세금 반올림을 묻는 Claude의 질문이 노치에 뜨고, 답을 받은 뒤 테스트 3개가 모두 통과합니다.">
</p>

## 에이전트

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/agents-all-1216.webp" alt="에이전트 탭: 에이전트별 한도와 작업 중인 세션"><br><sub>모든 에이전트의 한도와 세션</sub></td>
<td width="50%" align="center"><img src="assets/stills/session-steps-1216.webp" alt="세션의 단계와 파일 변경 내용"><br><sub>세션의 단계별 진행과 변경 내용</sub></td>
</tr>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-question-1216.webp" alt="선택지가 있는 Claude 질문에 노치에서 답하기"><br><sub>질문과 권한 요청에 노치에서 답하기</sub></td>
<td width="50%" align="center"><img src="assets/stills/security-alert-1216.webp" alt="비밀 정보를 외부로 보내는 명령을 실행 전 노치에서 보류"><br><sub>위험해 보이는 명령은 한 번 더 확인</sub></td>
</tr>
</table>

- Claude Code(CLI, 데스크톱 앱, VS Code), Codex(CLI, 데스크톱 앱), Gemini(Antigravity CLI, 앱) 지원. 에이전트가 원래 남기는 세션 파일을 그대로 읽어 따로 설정할 필요 없음
- 닫힌 노치에 실행 중인 도구가 보이고, 답변이 끝나거나 사용자 응답을 기다리면 드롭다운이 내려옴
- 5시간, 주간 한도와 날짜별 토큰, SSH 호스트 세션까지 지원

## 아이폰과 아이패드

맥 앞에 없어도 아이폰이나 아이패드에서 에이전트에게 답하고 일을 맡길 수 있습니다.

<p align="center">
  <img src="assets/mobile/ko-8-answer-1224.webp" width="30%" alt="대화에서 에이전트의 질문에 선택지를 골라 답하기">
  <img src="assets/mobile/ko-9-approval-1224.webp" width="30%" alt="실행 전에 막은 명령: 전체 명령 확인과 차단, 허용 버튼">
  <img src="assets/mobile/ko-7-conversation-1224.webp" width="30%" alt="세션 대화: 프롬프트, 답변, 도구 호출, 메시지 입력">
</p>

- **질문과 승인:** 에이전트 질문에 선택지를 골라 답하고, 승인이 필요한 명령을 허용하거나 거부합니다. 위험한 명령은 내용을 끝까지 확인한 뒤 Face ID로 승인합니다.
- **메시지와 새 세션:** Claude Code, Codex, Gemini 대화를 읽고 메시지를 보내고 사진도 첨부할 수 있습니다. 새 세션도 시작할 수 있으며, Gemini 새 세션은 아이폰 앱 1.0.2부터 지원합니다.
- **한도와 진행 상황:** 다이내믹 아일랜드와 잠금 화면에 에이전트별 한도, 작업 시간, 답을 기다리는 질문 수를 보여 줍니다.
- **맥 상태:** CPU, 메모리, 배터리, 앱별 데이터 사용량을 확인할 수 있습니다. CPU와 메모리는 아이폰 앱 1.0.2부터 표시됩니다.

<p align="center">
  <img src="assets/mobile/ko-6-island-1224.webp" width="44%" alt="다이내믹 아일랜드와 잠금 화면: 한도, 작업 시간, 답 대기">
  <img src="assets/mobile/ko-ipad-split-1224.webp" width="44%" alt="아이패드 미니 가로 화면: 대화 3개 분할 화면">
</p>

맥과는 Tailscale로 연결하며, QR 코드만 스캔하면 됩니다. 메시지, 승인, 새 세션 기능은 맥 앱 설정 → 모바일에서 켜야 합니다. 맥에 ClangNotch 2.3.0 이상이 필요합니다.

[App Store에서 받기](https://apps.apple.com/app/id6842360554) · [아이폰 앱 자세히](MOBILE.ko.md) · [개인정보 처리방침](PRIVACY.ko.md)

## 노치의 다른 기능

설정에서 하나씩 끌 수 있는 탭입니다.

<table>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-clipboard-1216.webp" alt="클립보드 기록"><br><sub>클립보드 기록</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-volume-1216.webp" alt="앱별 볼륨"><br><sub>앱별 볼륨</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-battery-1216.webp" alt="맥, 아이폰, 아이패드, 헤드폰 배터리"><br><sub>모든 기기 배터리</sub></td>
</tr>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-network-1216.webp" alt="속도 측정과 앱별 데이터 사용량"><br><sub>속도 측정과 앱별 데이터</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-sidecar-1216.webp" alt="아이패드 Sidecar와 디스플레이 배치"><br><sub>Sidecar와 디스플레이</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-keyboard-1216.webp" alt="키보드 잠금과 키 테스트"><br><sub>키보드 잠금과 키 테스트</sub></td>
</tr>
</table>

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-media-1216.webp" alt="노치 아래 재생 드롭다운"><br><sub>지금 재생 중, 출력 기기 선택까지</sub></td>
<td width="50%" align="center"><img src="assets/stills/dd-airpods-1216.webp" alt="유닛별 배터리와 케이스가 보이는 에어팟 드롭다운"><br><sub>에어팟, 헤드셋 연결 시 배터리</sub></td>
</tr>
</table>

<details>
<summary><strong>전체 기능</strong></summary>

**에이전트**

- Claude Code(CLI, 데스크톱 앱, VS Code), Codex(CLI, 데스크톱 앱), Gemini(Antigravity CLI, 앱) 실시간 상태 표시. `~/.claude/projects`, `~/.codex/sessions`, `~/.gemini`를 읽음
- 닫힌 노치에 실행 중인 도구가 보이며, 턴이 끝나면 체크 표시와 함께 Done으로 표시
- 작업이 끝나면 마지막 답변 첫 줄과 걸린 시간이 드롭다운으로 내려오고, 터미널 열기나 GUI 열기로 해당 세션이 실행 중인 터미널 탭이나 앱으로 바로 이동
- 권한 요청, `AskUserQuestion` 질문, 에이전트가 채팅 답변 끝에 남긴 질문에 노치에서 바로 답변(Gemini 포함). Codex 질문은 **설정 → Codex → 고급 → Codex 질문에 노치에서 답하기**를 켜면 답할 수 있음
- Claude Code, Codex의 위험해 보이는 명령은 실행 전 노치에서 한 번 더 확인. 권한 건너뛰기 세션 포함. 이미 실행된 명령도 검사하고, 답변에서 빠뜨리면 표시
- 응답을 기다리는 세션은 3, 5, 10분마다 다시 알림. 화면이 잠겨 있으면 완료음과 대기음을 끔
- 폴더별 세션 목록. 세션을 누르면 세션 화면이 열려 단계별 진행 상황과 파일 변경 내용이 보이며, 그 화면에서 해당 세션의 터미널이나 앱으로 이동
- 쉬는 세션이 목록에 남는 시간을 설정할 수 있고(기본 5분), 세션 항목을 우클릭해 고정하면 시간이 지나도 남음
- Claude가 띄운 서브에이전트도 세션 아래에 따로 표시되고, 닫힌 노치에는 서브에이전트마다 Claude 아이콘이 하나씩 더 붙음. Codex 세션은 Codex 앱의 스레드 이름으로 표시됨
- 세션 화면 위쪽에 컨텍스트 사용량 막대. 자동 압축이 가까워지면 "곧 압축될 수 있음" 표시

- Claude, Codex, Gemini의 5시간, 주간 한도와 리셋까지의 예상 사용량 표시
- 에이전트 탭: 모든 에이전트의 한도와 세션을 한 페이지에 모아서 표시하며, 에이전트별로 한도, 토큰(최근 1일, 30일, 누적), 날짜별 작업량 페이지 제공
- 세션 카드에 에이전트별, 날짜별 토큰과 평균 표시. 막대에 커서를 올리면 해당 날짜의 토큰 수 확인

- SSH 호스트에서 실행 중인 Claude Code 세션: 리눅스와 맥은 훅과 역방향 터널을 사용하고, 윈도우는 대화 기록을 읽어 옴
- SSH 호스트에서 실행 중인 Codex 세션: 리눅스, 맥, 윈도우 지원(호스트의 세션 기록을 읽어 오며, 호스트에 따로 설치할 것 없음)

**도구**

펼친 노치의 탭으로 하나씩 들어 있고, 설정에서 끌 수 있습니다.

- 클립보드 기록: 텍스트, 이미지, 파일(파일은 위치만 저장, 이미지는 앱을 끄면 삭제). 자주 쓰는 항목은 고정 가능. 다른 앱에서 복사하면 노치에서 작은 "복사됨" 드롭다운이 내려왔다 들어감
- 앱별 볼륨 제어
- iPad Sidecar 조절
- 다중 디스플레이 정렬에 빠르게 접근
- 맥, 블루투스 기기(서드파티 헤드셋, 키보드 포함), 아이폰, 아이패드 배터리 표시. 기기 항목을 우클릭해 닫힌 노치 표시 순위를 정함
- 순위를 정한 기기의 배터리가 20% 아래로 떨어지면(충전 중일 때는 제외) 닫힌 노치 날개에 표시. 왼쪽에 기기, 오른쪽에 배터리가 보이며 기기별로 끌 수 있음
- 속도 측정(Cloudflare 서버), 네트워크 정보, Wi-Fi와 테더링 환경의 앱별 데이터 사용량 확인
- 테더링: 집, 회사처럼 저장해 둔 장소에서 맥이 아이폰 개인용 핫스팟에 연결되어 있으면 노치가 Wi-Fi로 전환하도록 알림. 통신사 무관
- SKT 가입자 한정, 기본 꺼짐: 요금제의 공유 가능 데이터(통합공유 데이터) 잔여량을 T world 계정에서 읽어 테더링 중에 표시
- 키보드 잠금과 키 입력 테스트

펼친 노치에서는 ⌘1~⌘8로 탭을 전환합니다.

볼륨, 밝기 키를 활성화하면 시스템 표시 대신 ClangNotch 조절 창이 나타납니다.

- 볼륨을 바꿀 수 없는 출력 기기(HDMI, DisplayPort 모니터 스피커)도 볼륨 키로 줄일 수 있음. 화면 공유 시 소리가 섞이는 앱은 제외할 수 있음
- MonitorControl, Lunar, BetterDisplay로 외부 모니터 밝기를 조절한다면 밝기 키를 해당 앱으로 바이패스할 수 있음

음악이나 영상이 재생되면 닫힌 노치 왼쪽에 앨범 표지, 오른쪽에 소리에 맞춰 움직이는 음파가 뜹니다. 곡이 시작되면 미디어 드롭다운이 내려오며, 진행 막대와 이전, 재생, 다음 버튼, 출력 기기 선택 기능이 있습니다. 드롭다운을 핀으로 고정하면 계속 떠 있고, 원하는 위치로 끌어 옮길 수 있습니다.

에어팟이나 블루투스 헤드셋을 연결하면 노치에서 배터리 드롭다운이 내려옵니다. 에어팟은 케이스를 열면 바로 뜨고, 뚜껑을 닫으면 접힙니다. 한쪽을 케이스에서 꺼내면 유닛별 배터리가 따로 보이고, 한쪽만 끼면 착용한 쪽 유닛만 보입니다. 에어팟 맥스는 머리에 쓰면 뜨고, 벗으면 접힙니다.

맥 배터리가 부족해지면 같은 드롭다운이 20%에서 한 번, 10%에서 한 번 더 내려옵니다. 사용 중인 맥 모델의 그림으로 표시됩니다.

**노치와 설정**

- 닫힌 노치 날개에 커서를 올리면 날개가 메뉴 막대 쪽으로 옅어지고, 클릭은 그 아래 메뉴 막대로 전달됨. 노치 아래에 "가운데에 올려서 펼치기" 툴팁이 표시됨
- 노치를 표시할 디스플레이 선택(주 디스플레이 또는 연결된 다른 디스플레이)
- 디스플레이별 노치 색상: 배경 따라, 자동, 라이트, 다크, 바탕화면 사진에서 색 가져오기, 스포이드, 리퀴드 글래스(투명도, 버튼 모양). 바꾸는 동안 노치가 펼쳐져 결과를 바로 보여 줌
- 떠 있는 탭 막대의 탭 순서 변경 및 숨기기
- 열리기까지 대기 시간, 열릴 때와 끝날 때의 햅틱, 전체 화면에서도 표시
- 배터리 사용 시 글로우를 줄이는 배터리 절약 모드
- 설정 검색, 설정 → 정보의 "지금 확인"

</details>

## 보안 확인

샌드박스가 아님. 에이전트(Claude Code, Codex)와 같은 사용자 권한으로 돌며, 실행하려는 명령 문자열을 읽음.

| 보안 확인 | 상황 |
|---|---|
| 실행 전 멈춤 | 비밀 파일 외부 전송, ClangNotch나 보안 확인을 끄는 명령. 응답이 없으면 차단하며, 노치에 표시할 수 없을 때는 Claude Code가 직접 묻거나 명령이 차단됨 |
| 실행 후 경고 | 비밀 파일 읽기, 로그인 항목이나 셸 설정 파일 쓰기, `sudo`, 내려받아 바로 실행. 에이전트가 ClangNotch를 끄면 다음 실행 때 경고 |
| 복구 | 에이전트 설정에서 확인용 훅 삭제나 변경, 훅 전체 끄기, 훅 소켓 막기 |
| 놓침 | 같은 일을 스크립트 파일이나 라이브러리 호출(`os.kill`, `urllib`)로 실행, 실행 중에 계산한 값(프로세스 번호, 조합한 이름) 사용 |

<details>
<summary><strong>측정 결과</strong></summary>

- 공격 명령 111가지 (`tests/attack-cases.jsonl`, `tests/AttackCasesChecks.swift`로 실행): 경고 73, 지금은 기록만 8, 놓침 30. 개발자가 기능과 함께 만든 사례.
- 블랙박스 시험 26가지 (2026-12-13): 수정 전 차단 6, 실행 후 경고 8, 놓침 12. 수정 후 같은 26가지는 차단 9, 경고 또는 복구 8, 놓침 9 (남은 9가지는 모두 명령을 숨긴 경우, 이부분은 추후 개선 예정). Claude Opus 5.5(CVP Defense Access, auto 모드)가 소스를 보지 않고 무해한 대용 명령으로 시도.
- 개발자 환경에서 에이전트가 실제로 실행한 명령과 파일 작업 297,145건 중 경고가 뜬 건 0.4%. 대부분 `sudo`나 설정 파일 수정처럼 실제로 주의할 만한 작업이었고, 절반은 이 앱을 개발하며 생긴 것으로 일반적인 사용에서는 경고가 드묾.

</details>

## 설치

```bash
brew install --cask clang-error/tap/clangnotch
```

또는 [Releases](../../releases/latest)에서 `ClangNotch.dmg`를 받아 응용 프로그램 폴더로 끌어다 놓습니다. 업데이트는 자동으로 받아 두며, **재시작해서 업데이트**(설정 → 정보)를 누르면 설치됩니다. Homebrew로 설치했다면 `brew upgrade --cask clangnotch`로도 업데이트할 수 있습니다.

macOS 14.2 이상이 필요합니다. 노치가 없는 맥에서는 화면 위쪽에 같은 모양으로 표시됩니다. 윈도우 버전은 [ClangNotch for Windows](https://github.com/Clang-error/clangnotch-windows/releases/latest)에서 확인할 수 있습니다.

## 성능

| 상태 | CPU(코어 하나 기준) | CPU(전체 기준) | 메모리 |
|---|---|---|---|
| 아무것도 안 할 때 | 약 1.1% | 약 0.07% | 약 45MB |
| 에이전트 작업 중(노치 닫힘) | 약 2.4% | 약 0.16% | 약 45MB |

M5 Pro, 배터리 전원, 릴리스 빌드 환경에서 `top`으로 측정한 1분 평균입니다. 노치를 펼친 동안에는 애니메이션 때문에 사용량이 더 늘어나고, 닫으면 다시 내려갑니다.

움직이는 요소는 Core Animation 레이어로 그리며, 세션 파일은 바뀔 때만 읽고 시스템 프레임워크만 사용합니다(다운로드 크기 21.1MB).

<details>
<summary><strong>권한과 훅</strong></summary>

| 권한 | 쓰는 곳 |
|---|---|
| 손쉬운 사용 | 볼륨과 밝기 키, 키보드 잠금, 시스템 표시 옮기기 |
| 알림 | 배터리 부족 알림 |
| 위치 | Wi-Fi 이름 읽기(macOS는 위치 권한 없이는 제공하지 않음) |
| 로컬 네트워크 | Wi-Fi로 연결된 아이폰, 아이패드 배터리 |
| 오디오 캡처 | 앱별 볼륨 |
| 자동화(Terminal) | 세션이 실행 중인 탭으로 이동. Terminal에서 실행 중인 세션에만 해당 |

노치에서 승인하기 기능을 사용하면 `~/.claude/settings.json`과 `~/.codex/hooks.json`에 훅이 추가되며, 원래 파일은 백업해 둡니다. 훅은 현재 계정만 접근할 수 있는 `~/Library/Application Support/ClangNotch` 폴더의 소켓을 통해 통신합니다. Codex에서는 `/hooks`에서 새 훅을 한 번 신뢰해야 실행됩니다. Gemini는 `~/.gemini/config/hooks.json`에 항목을 하나 추가하고, Gemini를 끄면 제거합니다.

</details>

## 빌드

```bash
git clone https://github.com/Clang-error/clangnotch.git
cd clangnotch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

빌드 전에 프로젝트의 Signing 팀을 본인의 팀으로 변경해야 합니다.

## 라이선스

[MIT](LICENSE)
