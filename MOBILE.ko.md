<p align="center">
  <a href="MOBILE.md">English</a> · 한국어
</p>

# ClangNotch Mobile (베타)

ClangNotch의 아이폰 앱입니다. 맥에서 도는 Claude Code, Codex, Gemini 세션이 무엇을 하는지, 한도와 토큰을 아이폰에서 봅니다.

[TestFlight 베타 참여](https://testflight.apple.com/join/sAyxH86z)

맥에 ClangNotch 2.0.2 이상이 있어야 하고, 맥과 아이폰 모두 [Tailscale](https://tailscale.com)에 연결돼 있어야 합니다. 계정도 서버도 없이, 아이폰이 내 Tailscale 네트워크로 맥과 통신합니다

## 짝짓기

맥의 ClangNotch에서 **설정 → 모바일 → 모바일 앱 연결 → 기기 추가**를 열면 QR이 뜹니다. 아이폰 앱으로 찍거나 링크를 붙여 넣으면 됩니다.

<p align="center">
  <img src="assets/mobile/ko-0-pairing.webp" width="30%" alt="아이폰 앱의 짝짓기 화면">
</p>

## 에이전트

**전체**는 모든 에이전트의 한도를 한 페이지에 모아 5시간, 주간으로 바꿔 보고, 작업 중인 세션을 보여 줍니다. 답을 기다리는 세션이 맨 위에 오고, 세션마다 모델, 도는 곳, 서브에이전트와 백그라운드 셸이 보입니다.

에이전트마다 따로 페이지가 있어서 한도와 리셋 때까지의 예상 사용량, 세션, 토큰(최근 1일, 30일, 누적), 일별·주별 작업량을 봅니다.

<p align="center">
  <img src="assets/mobile/ko-1-overview-1213.webp" width="30%" alt="전체: 세 에이전트의 한도와 세션">
  <img src="assets/mobile/ko-2-claude-1213.webp" width="30%" alt="Claude 페이지: 한도, 세션, 토큰">
  <img src="assets/mobile/ko-3-gemini-1213.webp" width="30%" alt="Gemini 페이지: 한도, 세션, 토큰, 작업량">
</p>

마지막으로 읽은 정보를 아이폰에 남겨 두기 때문에, 앱을 열면 바로 보이고 맥이 답하는 대로 새로 바뀝니다.

## 대화 보기

세션을 누르면 그 세션의 대화가 열립니다. 내가 보낸 프롬프트, 에이전트의 답, 이어진 도구 호출을 하나로 접은 캡슐이 보이고, 캡슐은 눌러서 펼칩니다. 맥은 세션을 열 때만 대화를 보내고, 맨 위까지 올리면 이전 대화를 더 불러옵니다. Claude, Codex, Gemini 세션을 열 수 있고, SSH로 도는 Claude 세션만 빠집니다. 맥에 ClangNotch 2.1.0 이상이 있어야 합니다.

노치에서 답할 수 있는 질문을 기다리는 세션이면 아이폰에서 선택지를 골라 답합니다. Codex 질문은 맥의 설정 → Codex에서 **Codex 질문에 노치에서 답하기**를 켜야 합니다. 권한 요청은 맥에서 답합니다.

<p align="center">
  <img src="assets/mobile/ko-7-conversation-1213.webp" width="30%" alt="세션 대화: 프롬프트, 답, 접힌 도구">
  <img src="assets/mobile/ko-8-answer-1213.webp" width="30%" alt="선택지를 고르는 답 대기 질문">
</p>

## 네트워크와 배터리

**네트워크**는 맥의 앱마다 Wi-Fi와 테더링에서 쓴 데이터를 오늘, 7일, 30일로 보여 줍니다(ClangNotch에서 앱별 사용량을 켰을 때). **배터리**는 맥과 ClangNotch가 보는 기기(에어팟, 아이패드, 키보드)를 보여 줍니다.

<p align="center">
  <img src="assets/mobile/ko-4-network-1213.webp" width="30%" alt="네트워크: Wi-Fi 앱별 사용량">
  <img src="assets/mobile/ko-5-battery-1213.webp" width="30%" alt="배터리: 맥과 다른 기기">
</p>

## 다이내믹 아일랜드와 잠금화면

쉬는 동안에는 에이전트마다 한도를, 작업 중에는 누가 얼마나 일하는지를, 답을 기다리는 질문이 있으면 그 개수를 다이내믹 아일랜드에 보여 줍니다. 잠금화면에는 같은 내용과 맥 배터리가 뜹니다.

<p align="center">
  <img src="assets/mobile/ko-6-island-1213.webp" width="90%" alt="쉬는 중, 작업 중, 답 대기의 다이내믹 아일랜드와 작업 중, 쉬는 중의 잠금화면">
</p>

세션이 끝나면 다이내믹 아일랜드에 끝난 에이전트와 체크가 뜹니다. 앱을 닫아 둬도 다이내믹 아일랜드, 잠금화면, 한도 초기화 알림이 따라옵니다. 이 알림은 아무것도 저장하지 않는 중계 서버를 거치고, 기기를 추가할 때 맥이 허용할지 묻습니다.

[개인정보처리방침](PRIVACY.ko.md)
