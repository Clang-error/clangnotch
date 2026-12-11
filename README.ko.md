<p align="center">
  <img src="icon.png" width="128" alt="ClangNotch 아이콘">
</p>

> [!NOTE]
> **ClangNotch for Windows가 출시되었습니다.** 윈도우 화면 위에서도 동일한 노치로 Claude Code, Codex, Gemini 세션을 확인할 수 있습니다. [clangnotch-windows](https://github.com/Clang-error/clangnotch-windows/releases/latest)에서 경험해보세요!
>
> <img src="assets/windows-notch.webp" width="100%" alt="ClangNotch for Windows: Claude, Codex, Gemini 한도와 서브에이전트 두 개가 붙은 Claude 세션이 보이는 펼친 노치">

<h1 align="center">ClangNotch</h1>

<p align="center">
  <a href="README.md">English</a> · 한국어
</p>

<p align="center">
  내 코딩 에이전트를 맥 노치에서.
</p>

<p align="center">
  <img src="assets/demo-gemini.webp" width="100%" alt="Claude Code와 Gemini가 함께 작업: 펼친 노치의 두 한도와 오늘 토큰, 날개의 에이전트, 이어서 완료">
</p>

---

ClangNotch는 노치에 붙어서 코딩 에이전트가 지금 무슨 도구를 돌리는지, 응답이 끝났는지, 내 답을 기다리는지 보여 줍니다. Claude Code와 Codex는 원래 남기는 세션 파일을 읽고, Gemini는 ClangNotch가 넣어 두는 훅으로 받기 때문에 따로 설정하지 않아도 됩니다.


## 설치

[Releases](../../releases)에서 `ClangNotch.dmg`를 받아 응용 프로그램 폴더로 끌어다 놓습니다.

Apple 공증을 받은 앱이라 경고 없이 열립니다. 그다음부터는 새 버전을 알아서 받아 두고, **재시작해서 업데이트**(설정 → 정보)를 누르면 설치합니다. 새 베타가 있으면 설정 → 정보의 **베타 받기**로 받을 수 있고, 베타를 쓰는 중이면 새 베타도 알아서 받아 둡니다.

macOS 14.2 이상이 필요합니다. 노치가 없는 맥에서는 화면 위쪽에 같은 모양으로 뜹니다.

## 기능

**에이전트**

- Claude Code(CLI, 데스크톱 앱, VS Code), Codex(CLI, 데스크톱 앱), Gemini(Antigravity CLI, 앱)의 실시간 상태. `~/.claude/projects`, `~/.codex/sessions`, `~/.gemini`를 읽음
- 닫힌 노치에 지금 도는 도구 표시, 턴이 끝나면 체크 표시와 함께 Done
- 끝나면 마지막 답변 첫 줄과 걸린 시간이 내려오고, 터미널 열기, GUI 열기로 그 세션이 도는 터미널 탭이나 앱으로 바로 이동
- 권한 요청과 `AskUserQuestion` 질문에 노치에서 바로 답하기. Codex 질문은 노치에 띄우고 답은 Codex에서
- 답을 기다리는 세션은 3, 5, 10분마다 다시 알림. 완료음, 대기음은 화면이 잠겨 있으면 끔
- 폴더별 세션 목록. 세션을 누르면 세션 화면이 열려 단계별 진행과 파일 변경 내용이 보이고, 거기서 그 세션의 터미널이나 앱으로 이동
- 쉬는 세션이 목록에 남는 시간을 정할 수 있고(기본 5분), 세션 줄을 우클릭해 고정하면 시간이 지나도 남음
- Claude가 띄운 서브에이전트도 세션 아래에 따로 보이고, 닫힌 노치에는 하나마다 Claude 아이콘이 하나씩 더 붙음. Codex 세션은 Codex 앱의 스레드 이름으로 보임
- 세션 화면 위쪽에 컨텍스트 사용량 막대. 자동 압축이 가까우면 "곧 압축될 수 있음"을 표시

<p align="center">
  <img src="assets/demo-both.webp" width="80%" alt="세션 화면의 단계와 변경 내용, 이어서 Claude 질문과 Codex 질문에 노치에서 답하기">
</p>

- Claude, Codex, Gemini의 5시간, 주간 한도와 리셋 때까지의 예상 사용량
- 에이전트 탭: 모든 에이전트의 한도와 세션을 한 페이지에, 에이전트마다 한도, 토큰(최근 1일, 30일, 누적), 날짜별 작업량 페이지
- 세션 카드에 에이전트별 날짜별 토큰과 평균. 막대에 커서를 올리면 그날 토큰 수

<p align="center">
  <img src="assets/demo-agents.webp" width="80%" alt="에이전트 탭: 전체 한도, 이어서 Claude와 Gemini 페이지, 토큰 그래프의 날짜에 커서 올리기">
</p>

- SSH 호스트에서 도는 Claude Code 세션: 리눅스, 맥은 훅과 역방향 터널, 윈도우는 대화 기록을 읽어 옴
- SSH 호스트에서 도는 Codex 세션: 리눅스, 맥, 윈도우 (호스트의 세션 기록을 읽어 옴, 호스트에 설치하는 것 없음)

<p align="center">
  <img src="assets/demo-ssh.webp" width="80%" alt="SSH 호스트의 Claude Code 세션이 로컬 세션 옆에 보이고, 질문에 노치에서 답한 뒤 완료">
</p>

**도구**

펼친 노치의 탭으로 하나씩 들어 있고, 설정에서 끌 수 있습니다.

<p align="center">
  <img src="assets/demo-tools.webp" width="80%" alt="복사하면 노치에서 복사 드롭다운이 내려오고, 이어서 클립보드, 앱별 볼륨, 배터리, 속도 측정, 사이드카와 화면 정렬, 키 입력 테스트 탭">
</p>

- 클립보드 기록: 텍스트, 이미지, 파일(파일은 위치만 기억, 이미지는 앱을 끄면 지움). 자주 쓰는 건 고정가능. 다른 앱에서 복사하면 노치에서 작은 "복사됨" 드롭다운이 떨어졌다 들어감
- 앱별 볼륨 제어
- iPad 사이드카 조절
- 다중디스플레이 정렬 빠른접근
- 맥, 블루투스 기기(서드파티 헤드셋, 키보드 포함), 아이폰, 아이패드 배터리. 기기 칸을 우클릭해 닫힌 노치 순위를 정함
- 순위를 정한 기기가 20% 아래로 떨어지면(충전 중이면 빼고) 닫힌 노치 날개에 표시. 왼쪽에 기기, 오른쪽에 배터리. 기기별로 끌 수 있음
- 속도 측정(Cloudflare 서버)과 네트워크 정보, Wi-Fi와 테더링에서 앱마다 쓴 데이터
- 테더링: 집, 회사처럼 저장한 장소에서 맥이 아이폰 개인용 핫스팟에 붙어 있으면 노치가 Wi-Fi로 바꾸라고 알림. 통신사 상관없음
- SKT 가입자 한정, 기본 꺼짐: 요금제에서 공유해 줄 수 있는 데이터(통합공유 데이터) 남은 양을 T world 계정에서 읽어 테더링 중에 표시
- 키보드 잠금과 키 입력 테스트

펼친 노치에서는 ⌘1~⌘7로 탭을 옮깁니다.

볼륨, 밝기 키를 활성화하면 시스템 표시 대신 ClangNotch 조절창이 표시됩니다.

- 볼륨을 못 바꾸는 출력(HDMI, DisplayPort 모니터 스피커)도 볼륨 키로 줄임. 화면 공유에 소리가 섞이는 앱은 빼 둘 수 있음
- MonitorControl, Lunar, BetterDisplay로 외부 모니터 밝기를 조절한다면 밝기 키를 그 앱에 바이패스 시킬 수 있음

<p align="center">
  <img src="assets/demo-osd.webp" width="60%" alt="노치 아래에 뜨는 볼륨, 밝기 조절창">
</p>

음악이나 영상이 재생되면 닫힌 노치 왼쪽에 앨범 그림, 오른쪽에 소리에 맞춰 움직이는 음파가 뜹니다. 곡이 시작되면 미디어 드롭다운이 내려오고, 진행 막대와 이전, 재생, 다음, 출력 장치 선택이 있습니다. 드롭다운을 핀으로 고정하면 계속 떠 있고, 원하는 곳으로 끌어 옮길 수 있습니다.

<p align="center">
  <img src="assets/demo-media.webp" width="80%" alt="노치에서 내려오는 미디어 드롭다운, 닫힌 노치의 앨범 그림과 음파, 핀으로 고정해 끌어 옮긴 드롭다운">
</p>

에어팟이나 블루투스 헤드셋을 연결하면 노치에서 배터리 드롭다운이 내려옵니다. 에어팟은 케이스를 열 때 바로 뜨고, 뚜껑을 닫으면 접힙니다. 한쪽을 케이스에서 꺼내면 유닛마다 배터리가 따로 보이고, 한쪽만 끼면 착용한 쪽 유닛만 보입니다. 에어팟 맥스는 머리에 쓸 때 뜨고 벗으면 접힙니다.

<p align="center">
  <img src="assets/demo-airpods.webp" width="60%" alt="에어팟 프로: 케이스를 열고, 한쪽을 꺼내고, 뚜껑을 닫으면 드롭다운이 접힘. 이어서 에어팟 맥스 드롭다운">
</p>

맥 배터리가 부족해지면 같은 드롭다운이 20%에서 한 번, 10%에서 한 번 더 내려옵니다. 쓰고 있는 맥의 모델 그림으로 그려집니다.

<p align="center">
  <img src="assets/demo-macbattery.webp" width="60%" alt="20%에서, 이어서 10%에서 노치에서 내려오는 맥북 프로 배터리 부족 드롭다운">
</p>

**노치와 설정**

- 닫힌 노치 날개에 커서를 올리면 날개가 메뉴 막대 쪽으로 옅어지고, 클릭은 그 아래 메뉴 막대로 감. 노치 아래에 "가운데에 올려서 펼치기" 툴팁이 뜸
- 노치를 표시할 디스플레이 선택(주 디스플레이 또는 연결된 다른 디스플레이)
- 디스플레이마다 노치 색: 배경 따라, 자동, 라이트, 다크, 바탕화면 사진에서 색 가져오기, 스포이드, 리퀴드 글래스(투명도, 버튼 모양). 바꾸는 동안 노치가 펼쳐져 바로 보여 줌
- 떠 있는 탭 막대의 탭 순서 바꾸기, 숨기기
- 열리기까지 기다리는 시간, 열릴 때, 끝날 때 햅틱, 전체 화면에서도 표시
- 배터리로 쓸 때 글로우를 줄이는 배터리 절약 모드
- 메뉴 막대 아이콘(세션 수, 키보드 잠금, 설정)
- 설정 검색, 설정 → 정보의 "지금 확인"

<p align="center">
  <img src="assets/demo-wings.webp" width="60%" alt="닫힌 노치 날개에 커서를 올리면 날개가 옅어지며 가려졌던 메뉴바 아이콘이 보이고, 노치 아래에 툴팁이 뜸">
</p>

## ClangNotch Mobile (베타)

맥의 세션, 한도, 토큰을 아이폰에서 봅니다. 세션을 열면 대화를 읽고 질문에 답할 수 있습니다. Tailscale 위에서 QR로 맥과 짝짓고, 맥에 ClangNotch 2.0.2 이상(대화 보기는 2.1.0 이상)이 있어야 합니다.

<p align="center">
  <img src="assets/mobile/ko-1-overview.webp" width="30%" alt="아이폰 앱의 전체 페이지: 세 에이전트의 한도와 세션">
  <img src="assets/mobile/ko-3-gemini.webp" width="30%" alt="Gemini 페이지: 한도, 세션, 토큰, 작업량">
  <img src="assets/mobile/ko-7-conversation.webp" width="30%" alt="세션 대화: 프롬프트, 답, 접힌 도구">
</p>

[TestFlight 베타 참여](https://testflight.apple.com/join/sAyxH86z) · [아이폰 앱 더 보기](MOBILE.ko.md) · [개인정보처리방침](PRIVACY.ko.md)

## 성능

하루 종일 노치에 켜 두어도 티 나지 않게 만들었습니다.

| 상태 | CPU, 코어 하나 기준 | CPU, 전체 기준 | 메모리 |
|---|---|---|---|
| 아무것도 안 할 때 | 약 0.9% | 약 0.06% | 약 35MB |
| 에이전트 작업 중, 노치 닫힘 | 약 2% | 약 0.13% | 약 40MB |

M5 Pro, 배터리 전원, 릴리스 빌드에서 `top`으로 잰 1분 평균. 노치를 펼친 동안에는 애니메이션 때문에 더 쓰고, 닫으면 다시 내려감.

- 움직이는 것(글로우, 날개 알약의 밑줄, 상태 점)은 전부 Core Animation 레이어: 시스템이 화면 주사율로 그리고, 앱은 프레임마다 일하지 않음
- 세션 파일은 파일 시스템 이벤트로 지켜보다가 바뀔 때만 읽음
- 외부 라이브러리 없이 시스템 프레임워크만 사용, 내려받는 크기 7.8MB
- 배터리로 쓸 때 배터리 절약 모드가 글로우를 초당 30프레임으로 제한

## 권한

| 권한 | 쓰는 곳 |
|---|---|
| 손쉬운 사용 | 볼륨, 밝기 키, 키보드 잠금, 시스템 표시 옮기기 |
| 알림 | 배터리 부족 알림 |
| 위치 | Wi-Fi 이름 읽기(macOS가 위치 권한 없이는 안 알려 줌) |
| 로컬 네트워크 | Wi-Fi로 연결된 아이폰, 아이패드 배터리 |
| 오디오 캡처 | 앱별 볼륨 |
| 자동화(Terminal) | 세션이 도는 탭으로 이동. Terminal에서 도는 세션일 때만 |

노치에서 승인하기를 쓰면 `~/.claude/settings.json`과 `~/.codex/hooks.json`에 훅이 추가되고, 원래 파일은 백업해 둡니다. 훅은 이 계정만 열 수 있는 `~/Library/Application Support/ClangNotch` 폴더의 소켓으로 보냅니다. Codex는 새 훅을 `/hooks`에서 한 번 신뢰해야 실행합니다. Gemini는 `~/.gemini/config/hooks.json`에 항목 하나를 넣고, Gemini를 끄면 뺍니다.

## 빌드

```bash
git clone https://github.com/Clang-error/clangnotch.git
cd clangnotch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

빌드 전에 프로젝트의 Signing 설정에서 본인 개발 팀으로 바꿔 주세요.

## 라이선스

[MIT](LICENSE)
