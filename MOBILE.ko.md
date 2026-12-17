<p align="center">
  <a href="MOBILE.md">English</a> · 한국어
</p>

# ClangNotch Mobile (베타)

ClangNotch의 아이폰 앱입니다. 맥에서 실행 중인 Claude Code, Codex, Gemini 세션의 작업 내용과 한도, 토큰을 아이폰에서 확인합니다.

[TestFlight 베타 참여](https://testflight.apple.com/join/sAyxH86z)

맥에 ClangNotch 2.0.2 이상이 필요하고, 맥과 아이폰 모두 [Tailscale](https://tailscale.com)에 연결되어 있어야 합니다. 계정이나 서버 없이 아이폰이 내 Tailscale 네트워크를 통해 맥과 통신합니다.

## 기기 연결

맥의 ClangNotch에서 **설정 → 모바일 → 모바일 앱 연결 → 기기 추가**를 열면 QR 코드가 표시됩니다. 아이폰 앱으로 스캔하거나 링크를 붙여 넣으면 연결됩니다.

<p align="center">
  <img src="assets/mobile/ko-0-pairing-1218.webp" width="30%" alt="아이폰 앱의 기기 연결 화면">
</p>

## 에이전트

**전체**에서는 모든 에이전트의 한도를 한 페이지에 모아 5시간과 주간 단위로 전환해 보고, 작업 중인 세션도 함께 확인할 수 있습니다. 답변을 기다리는 세션이 맨 위에 오며, 세션마다 모델, 실행 위치, 서브에이전트, 백그라운드 셸이 표시됩니다.

에이전트마다 별도의 페이지가 있어 한도와 초기화까지의 예상 사용량, 세션, 토큰(최근 1일, 30일, 누적), 일별 및 주별 작업량을 확인할 수 있습니다.

<p align="center">
  <img src="assets/mobile/ko-1-overview-1218.webp" width="30%" alt="전체: 세 에이전트의 한도와 세션">
  <img src="assets/mobile/ko-2-claude-1218.webp" width="30%" alt="Claude 페이지: 한도, 세션, 토큰">
  <img src="assets/mobile/ko-3-gemini-1218.webp" width="30%" alt="Gemini 페이지: 한도, 세션, 토큰, 작업량">
</p>

마지막으로 불러온 정보를 아이폰에 저장해 두기 때문에, 앱을 열면 바로 표시되고 맥이 응답하는 대로 최신 정보로 갱신됩니다.

## 대화 보기

세션을 누르면 해당 세션의 대화가 열립니다. 내가 보낸 프롬프트, 에이전트의 답변, 연속된 도구 호출을 하나로 접어 둔 캡슐이 표시되며, 캡슐을 눌러 펼칠 수 있습니다. 맥은 세션을 열 때만 대화를 전송하고, 맨 위로 스크롤하면 이전 대화를 더 불러옵니다. Claude, Codex, Gemini 세션을 열 수 있으며, SSH로 실행 중인 Claude 세션만 제외됩니다. 맥에 ClangNotch 2.1.0 이상이 필요합니다.

노치에서 응답할 수 있는 질문이 대기 중인 세션이라면 아이폰에서 선택지를 골라 답할 수 있습니다. Codex 질문에 답하려면 맥의 설정 → Codex에서 **Codex 질문에 노치에서 답하기**를 켜야 합니다. 권한 요청은 맥에서 응답해야 합니다.

<p align="center">
  <img src="assets/mobile/ko-7-conversation-1218.webp" width="30%" alt="세션 대화: 프롬프트, 답변, 접힌 도구 호출">
  <img src="assets/mobile/ko-8-answer-1218.webp" width="30%" alt="선택지를 고르는 답변 대기 질문">
</p>

## 네트워크와 배터리

**네트워크**에서는 맥의 앱별 Wi-Fi 및 테더링 데이터 사용량을 오늘, 7일, 30일 기준으로 확인할 수 있습니다(ClangNotch에서 앱별 사용량을 켠 경우). **배터리**에서는 맥과 ClangNotch가 감지하는 기기(에어팟, 아이패드, 키보드)의 배터리 상태를 보여 줍니다.

<p align="center">
  <img src="assets/mobile/ko-4-network-1218.webp" width="30%" alt="네트워크: 앱별 Wi-Fi 사용량">
  <img src="assets/mobile/ko-5-battery-1218.webp" width="30%" alt="배터리: 맥과 다른 기기">
</p>

## 다이내믹 아일랜드와 잠금 화면

대기 중에는 에이전트별 한도를, 작업 중에는 어떤 에이전트가 얼마나 작업하고 있는지를, 답변을 기다리는 질문이 있으면 그 개수를 다이내믹 아일랜드에 보여 줍니다. 잠금 화면에는 같은 내용과 맥 배터리 상태가 함께 표시됩니다.

<p align="center">
  <img src="assets/mobile/ko-6-island-1213.webp" width="90%" alt="다이내믹 아일랜드(대기 중, 작업 중, 답변 대기)와 잠금 화면(작업 중, 대기 중)">
</p>

세션이 끝나면 다이내믹 아일랜드에 완료된 에이전트와 체크 표시가 나타납니다. 앱을 닫아 두어도 다이내믹 아일랜드, 잠금 화면, 한도 초기화 알림이 계속 전달됩니다. 이 알림은 아무것도 저장하지 않는 중계 서버를 거치며, 기기를 추가할 때 맥에서 허용 여부를 묻습니다.

[개인정보처리방침](PRIVACY.ko.md)
