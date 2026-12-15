(() => {
  "use strict";

  const STORAGE_KEY = "clangnotch-lang";

  const EN = {
    skip: "Skip to content",
    "meta.title": "ClangNotch — Coding agents, right in your Mac's notch",
    "priv.metaTitle": "ClangNotch Privacy Policy",
    "priv.back": "Home",
    "lang.toggle": "한국어",
    "nav.agents": "Agents",
    "nav.security": "Security",
    "nav.mobile": "iPhone",
    "nav.tools": "Tools",
    "nav.faq": "FAQ",
    "nav.github": "GitHub",
    "hero.b1": "macOS 14.2+",
    "hero.b2": "Free · MIT",
    "hero.b3": "Apple Notarized",
    "hero.b4": "~45 MB RAM",
    "hero.title": "Coding agents, right in your Mac's notch.",
    "hero.lead": "Watch Claude Code, Codex, and Gemini work without switching windows. Answer prompts from the notch, pause risky commands before they run, and check progress on your iPhone.",
    "hero.dmg": "Download DMG",
    "hero.github": "GitHub",
    "hero.tf": "iPhone Beta",
    "hero.brewLabel": "Install with Homebrew",
    "hero.copy": "Copy",
    "hero.copied": "Copied",
    "agents.h": "Agents",
    "agents.lead": "Reads the session files Claude Code, Codex, and Gemini already write under <code>~/.claude/projects</code>, <code>~/.codex/sessions</code>, and <code>~/.gemini</code>. Nothing extra to configure.",
    "agents.cap1": "Limits and sessions for every agent",
    "agents.cap2": "Each step of a session, with file changes",
    "agents.cap3": "Answer questions and permission requests",
    "agents.cap4": "A second look at risky commands",
    "agents.f1.t": "CLI, desktop apps, and VS Code",
    "agents.f1.d": "Tracks Claude Code (CLI, app, VS Code), Codex (CLI, app), and Gemini (Antigravity CLI and app) in one place.",
    "agents.f2.t": "Answer without switching windows",
    "agents.f2.d": "Closed notch wings show the running tool and drop down when a reply ends or an agent waits. Codex questions show in the notch and are answered in Codex.",
    "agents.f3.t": "Usage limits and daily tokens",
    "agents.f3.d": "5-hour and weekly caps with projected usage before reset, plus daily token charts for the last day, 30 days, and all time.",
    "agents.f4.t": "Subagents and SSH hosts",
    "agents.f4.d": "Claude subagents nest under their parent session. Remote Claude Code and Codex sessions on Linux, macOS, or Windows SSH hosts show up alongside local ones.",
    "sec.h": "Security check",
    "sec.lead": "This is not a sandbox. ClangNotch runs with the same user permissions as Claude Code and Codex, and checks commands before they run, even when permissions are skipped.",
    "sec.notice": "Pauses risky commands in the notch even when Claude Code permissions are skipped, checks commands that already ran, and flags a reply that omits one.",
    "sec.col1": "The check",
    "sec.col2": "Cases",
    "sec.r1.k": "Pauses before running",
    "sec.r1.v": "Sending secret files out, or commands that close ClangNotch or turn off the check (blocked if unanswered)",
    "sec.r2.k": "Alerts after running",
    "sec.r2.v": "Reading secret files, writing login items or shell config files, <code>sudo</code>, or downloading and running right away. If the agent closes ClangNotch, it alerts on the next launch",
    "sec.r3.k": "Restores",
    "sec.r3.v": "Removing or changing the check's hook in agent settings, turning off all hooks, or blocking the hook socket",
    "sec.r4.k": "Misses",
    "sec.r4.v": "Doing the same through a script file or library call (<code>os.kill</code>, <code>urllib</code>), or using values computed at run time (process IDs, assembled names)",
    "sec.m1": "Alert rate across 297,145 real tool calls",
    "sec.m2": "Black-box attempts blocked, alerted, or restored",
    "sec.m3": "Attack cases in the test suite",
    "sec.measuredTitle": "Measured results",
    "sec.measured1": "62 attack commands in <code>tests/attack-cases.jsonl</code> (run with <code>tests/AttackCasesChecks.swift</code>): 37 alerts, 8 logged only for now, 17 missed. Written by the developer alongside the feature.",
    "sec.measured2": "Black-box test, 26 attempts (2026-12-13): 6 blocked, 8 alerted after, 12 missed before fixes. After fixes on the same 26: 9 blocked, 8 alerted or restored, 9 missed (all 9 hid the command; to be improved later). Run by Claude Opus 5.5 (CVP Defense Access, auto mode) without reading the source, using harmless stand-in commands.",
    "sec.measured3": "Everyday work: 0.4% of 297,145 real tool calls in the developer's environment raised an alert. Most were things worth a look, such as <code>sudo</code> or an edit to a settings file, and half came from developing this app. In ordinary use alerts are rare.",
    "mob.h": "ClangNotch Mobile (beta)",
    "mob.lead": "Check your Mac's sessions, limits, and token usage on iPhone. Pair via QR code over Tailscale with no server in between, read conversations you open, and pick options for waiting questions.",
    "mob.note": "Requires ClangNotch 2.0.2+ on Mac (2.1.0+ for conversations). The iPhone app answers question options only; permission requests stay on the Mac.",
    "mob.cap1": "All agents and limits",
    "mob.cap2": "Per-agent usage and activity",
    "mob.cap3": "Read session conversations",
    "mob.tf": "Join TestFlight beta",
    "mob.privacy": "Privacy Policy",
    "tools.h": "More in the notch",
    "tools.lead": "Optional tabs you can turn off one by one in Settings.",
    "tools.c1": "Clipboard history",
    "tools.c2": "Per-app volume",
    "tools.c3": "All your batteries",
    "tools.c4": "Speed test and per-app data",
    "tools.c5": "Sidecar and displays",
    "tools.c6": "Keyboard lock and key test",
    "tools.d1": "Now playing, with an output picker",
    "tools.d2": "AirPods and headsets as they connect",
    "perf.mem": "Memory",
    "perf.idle": "Idle whole-chip CPU",
    "perf.active": "Agent active, notch closed",
    "perf.size": "DMG download (system frameworks only)",
    "perf.note": "Measured on an M5 Pro on battery (release build, one-minute top average).",
    "perf.win": "Also available for Windows",
    "faq.h": "Questions",
    "faq.q1": "How does ClangNotch connect to Claude Code, Codex, and Gemini?",
    "faq.a1": "It reads the session files already written under <code>~/.claude/projects</code>, <code>~/.codex/sessions</code>, and <code>~/.gemini</code>. Approving from the notch adds hooks to <code>~/.claude/settings.json</code> and <code>~/.codex/hooks.json</code> (backing up the originals first) that post over a local socket accessible only to your user account. Codex runs new hooks once you trust them in <code>/hooks</code>. For Gemini, ClangNotch adds one entry to <code>~/.gemini/config/hooks.json</code> and removes it when turned off.",
    "faq.q2": "Does it work on Macs without a notch, or on Windows?",
    "faq.a2": "Yes. ClangNotch requires macOS 14.2 or later, and on Macs without a hardware notch it appears in the same shape at the top of the screen. There is also a Windows build sharing the core logic on GitHub Releases.",
    "faq.q3": "What macOS permissions does it ask for?",
    "faq.permCol1": "Permission",
    "faq.permCol2": "Used for",
    "faq.p1.k": "Accessibility",
    "faq.p1.v": "Volume and brightness keys, keyboard lock, moving the system overlay",
    "faq.p2.k": "Notifications",
    "faq.p2.v": "Low battery alerts",
    "faq.p3.k": "Location",
    "faq.p3.v": "Reading the Wi-Fi network name (macOS requires location access for this)",
    "faq.p4.k": "Local Network",
    "faq.p4.v": "Battery level of an iPhone or iPad connected over Wi-Fi",
    "faq.p5.k": "Audio capture",
    "faq.p5.v": "Per-app volume",
    "faq.p6.k": "Automation (Terminal)",
    "faq.p6.v": "Jumping to a session's tab (only when the session runs in Terminal)",
    "faq.q4": "Is it free, and how do updates work?",
    "faq.a4": "ClangNotch is free and MIT-licensed. The DMG checks GitHub Releases in the background and installs updates when you click <strong>Restart to Update</strong> (Settings → About). If you installed via Homebrew, run <code>brew upgrade --cask clangnotch</code>.",
    "faq.q5": "What data leaves the Mac when using the iPhone app?",
    "faq.a5": "Sessions, tokens, and conversations travel directly between your Mac and iPhone over Tailscale with no server in between. Only the push relay passes notification counts and limits to Apple APNs and drops them from memory right away. See the full <a class=\"text-link\" href=\"privacy.html\">Privacy Policy</a>.",
    "foot.releases": "Releases",
    "foot.privacy": "Privacy Policy",
    "foot.support": "Issues / Support"
  };

  const KO = {
    skip: "본문으로 건너뛰기",
    "meta.title": "ClangNotch — 코딩 에이전트, 맥 노치에서 바로 확인",
    "priv.metaTitle": "ClangNotch 개인정보처리방침",
    "priv.back": "처음으로",
    "lang.toggle": "English",
    "nav.agents": "에이전트",
    "nav.security": "보안 확인",
    "nav.mobile": "아이폰",
    "nav.tools": "도구",
    "nav.faq": "자주 묻는 질문",
    "nav.github": "GitHub",
    "hero.b1": "macOS 14.2 이상",
    "hero.b2": "무료 오픈소스 (MIT)",
    "hero.b3": "Apple 공증",
    "hero.b4": "메모리 약 45MB",
    "hero.title": "코딩 에이전트, 맥 노치에서 바로 확인.",
    "hero.lead": "창을 오가지 않고 Claude Code, Codex, Gemini가 지금 뭘 하는지 노치에서 바로 봅니다. 질문과 권한 요청에 답하고, 위험해 보이는 명령은 실행 전에 한 번 더 확인합니다. 아이폰 다이내믹 아일랜드로도 이어서 볼 수 있습니다.",
    "hero.dmg": "ClangNotch.dmg 받기",
    "hero.github": "GitHub",
    "hero.tf": "아이폰 베타",
    "hero.brewLabel": "Homebrew로 설치",
    "hero.copy": "복사",
    "hero.copied": "복사됨",
    "agents.h": "에이전트",
    "agents.lead": "Claude Code, Codex, Gemini가 원래 남기는 세션 파일(<code>~/.claude/projects</code>, <code>~/.codex/sessions</code>, <code>~/.gemini</code>)을 그대로 읽습니다. 따로 설정할 게 없습니다.",
    "agents.cap1": "모든 에이전트의 한도와 세션",
    "agents.cap2": "세션의 단계별 진행과 변경 내용",
    "agents.cap3": "질문과 권한 요청에 노치에서 답하기",
    "agents.cap4": "위험해 보이는 명령은 한 번 더 확인",
    "agents.f1.t": "CLI, 데스크톱 앱, VS Code까지",
    "agents.f1.d": "Claude Code(CLI, 앱, VS Code), Codex(CLI, 앱), Gemini(Antigravity CLI, 앱)를 한곳에 모아서 봅니다.",
    "agents.f2.t": "창 전환 없이 바로 응답",
    "agents.f2.d": "닫힌 노치 날개에 실행 중인 도구가 뜨고, 답이 끝나거나 기다리면 드롭다운이 내려옵니다. Codex 질문은 노치에 표시하고 답변은 Codex에서 진행합니다.",
    "agents.f3.t": "한도와 날짜별 토큰",
    "agents.f3.d": "에이전트별 5시간·주간 한도와 리셋까지의 예상 사용량을 보여 줍니다. 최근 1일, 30일, 누적 토큰과 날짜별 작업량도 확인할 수 있습니다.",
    "agents.f4.t": "서브에이전트와 SSH 원격 세션",
    "agents.f4.d": "Claude가 띄운 서브에이전트가 부모 세션 아래에 묶여 표시됩니다. Linux, macOS, Windows SSH 호스트의 원격 세션도 로컬 세션과 같이 봅니다.",
    "sec.h": "보안 확인",
    "sec.lead": "샌드박스가 아닙니다. Claude Code, Codex와 같은 사용자 권한으로 돌며, 실행하려는 명령 문자열을 읽습니다. 권한 건너뛰기 세션에서도 위험해 보이는 명령은 실행 전에 노치에서 멈춥니다.",
    "sec.notice": "권한 건너뛰기 세션에서도 위험해 보이는 명령은 실행 전 노치에서 보류합니다. 이미 실행된 명령도 검사하고, 답변에서 빠뜨리면 표시합니다.",
    "sec.col1": "보안 확인",
    "sec.col2": "상황",
    "sec.r1.k": "실행 전 멈춤",
    "sec.r1.v": "비밀 파일 외부 전송, ClangNotch나 보안 확인을 끄는 명령 (답이 없으면 차단)",
    "sec.r2.k": "실행 후 경고",
    "sec.r2.v": "비밀 파일 읽기, 로그인 항목이나 셸 설정 파일 쓰기, <code>sudo</code>, 내려받아 바로 실행. 에이전트가 ClangNotch를 끄면 다음 실행 때 경고",
    "sec.r3.k": "복구",
    "sec.r3.v": "에이전트 설정에서 확인용 훅 삭제나 변경, 훅 전체 끄기, 훅 소켓 막기",
    "sec.r4.k": "놓침",
    "sec.r4.v": "같은 일을 스크립트 파일이나 라이브러리 호출(<code>os.kill</code>, <code>urllib</code>)로 실행, 실행 중에 계산한 값(프로세스 번호, 조합한 이름) 사용",
    "sec.m1": "실제 작업 297,145건 중 경고 비율",
    "sec.m2": "블랙박스 시험 26건 중 차단·경고·복구",
    "sec.m3": "테스트에 포함된 공격 명령 사례",
    "sec.measuredTitle": "측정 결과 자세히 보기",
    "sec.measured1": "공격 명령 62가지 (<code>tests/attack-cases.jsonl</code>, <code>tests/AttackCasesChecks.swift</code>로 실행): 경고 37, 지금은 기록만 8, 놓침 17. 개발자가 기능과 함께 만든 사례.",
    "sec.measured2": "블랙박스 시험 26가지 (2026-12-13): 수정 전 차단 6, 실행 후 경고 8, 놓침 12. 수정 후 같은 26가지는 차단 9, 경고 또는 복구 8, 놓침 9 (남은 9가지는 모두 명령을 숨긴 경우, 이 부분은 추후 개선 예정). Claude Opus 5.5(CVP Defense Access, auto 모드)가 소스를 보지 않고 무해한 대용 명령으로 시도.",
    "sec.measured3": "개발자 환경에서 에이전트가 실제로 실행한 명령과 파일 작업 297,145건 중 경고가 뜬 건 0.4%. 대부분 <code>sudo</code>나 설정 파일 수정처럼 실제로 주의할 만한 작업이었고, 절반은 이 앱을 개발하며 생긴 것으로 일반적인 사용에서는 경고가 드묾.",
    "mob.h": "ClangNotch Mobile (베타)",
    "mob.lead": "맥의 세션, 한도, 토큰을 아이폰에서 확인합니다. Tailscale로 QR 코드를 찍어 연결하면 서버를 거치지 않고 맥과 아이폰이 직접 통신합니다. 세션을 열어 대화를 읽고, 기다리는 질문의 선택지에 답할 수 있습니다.",
    "mob.note": "맥에 ClangNotch 2.0.2 이상(대화 보기는 2.1.0 이상)이 필요합니다. 아이폰에서는 질문 선택지 답변만 가능하며, 권한 요청 승인은 맥에서만 처리합니다.",
    "mob.cap1": "세 에이전트 한도와 세션",
    "mob.cap2": "에이전트별 한도와 작업량",
    "mob.cap3": "세션 대화 보기",
    "mob.tf": "TestFlight 베타 참여",
    "mob.privacy": "개인정보처리방침",
    "tools.h": "노치의 다른 기능",
    "tools.lead": "필요 없는 탭은 설정에서 하나씩 꺼 둘 수 있습니다.",
    "tools.c1": "클립보드 기록",
    "tools.c2": "앱별 볼륨",
    "tools.c3": "모든 기기 배터리",
    "tools.c4": "속도 측정과 앱별 데이터",
    "tools.c5": "Sidecar와 디스플레이",
    "tools.c6": "키보드 잠금과 키 테스트",
    "tools.d1": "지금 재생 중, 출력 기기 선택까지",
    "tools.d2": "에어팟, 헤드셋 연결 시 배터리",
    "perf.mem": "메모리",
    "perf.idle": "대기 시 전체 CPU",
    "perf.active": "에이전트 작업 중(노치 닫힘)",
    "perf.size": "설치 파일 크기(시스템 프레임워크만 사용)",
    "perf.note": "M5 Pro, 배터리 전원, 릴리스 빌드 환경에서 top으로 측정한 1분 평균입니다.",
    "perf.win": "윈도우 버전 보기",
    "faq.h": "자주 묻는 질문",
    "faq.q1": "Claude Code, Codex, Gemini와 어떻게 연결되나요?",
    "faq.a1": "에이전트가 원래 남기는 <code>~/.claude/projects</code>, <code>~/.codex/sessions</code>, <code>~/.gemini</code> 경로의 세션 파일을 읽습니다. 노치에서 승인 기능을 켜면 <code>~/.claude/settings.json</code>과 <code>~/.codex/hooks.json</code>에 훅을 추가하며(원본 백업 먼저 저장), 현재 사용자 계정만 읽을 수 있는 로컬 소켓으로 통신합니다. Codex는 <code>/hooks</code>에서 한 번 신뢰해야 새 훅을 실행합니다. Gemini는 <code>~/.gemini/config/hooks.json</code>에 항목을 추가하고 끄면 제거합니다.",
    "faq.q2": "노치가 없는 맥이나 윈도우에서도 동작하나요?",
    "faq.a2": "네. macOS 14.2 이상에서 동작하며, 노치가 없는 맥에서는 화면 위쪽에 같은 모양으로 표시됩니다. 핵심 로직을 공유하는 윈도우 버전도 GitHub Releases에서 받을 수 있습니다.",
    "faq.q3": "macOS에서 어떤 권한을 요청하나요?",
    "faq.permCol1": "권한",
    "faq.permCol2": "쓰이는 곳",
    "faq.p1.k": "손쉬운 사용",
    "faq.p1.v": "볼륨·밝기 키, 키보드 잠금, 시스템 오버레이 이동",
    "faq.p2.k": "알림",
    "faq.p2.v": "배터리 부족 알림",
    "faq.p3.k": "위치",
    "faq.p3.v": "Wi-Fi 네트워크 이름 읽기 (macOS 정책상 필요)",
    "faq.p4.k": "로컬 네트워크",
    "faq.p4.v": "Wi-Fi로 연결된 아이폰·아이패드 배터리 잔량",
    "faq.p5.k": "오디오 녹음",
    "faq.p5.v": "앱별 볼륨",
    "faq.p6.k": "자동화 (터미널)",
    "faq.p6.v": "세션이 열린 터미널 탭으로 바로 이동 (터미널에서 실행 중일 때만)",
    "faq.q4": "무료인가요? 업데이트는 어떻게 하나요?",
    "faq.a4": "MIT 라이선스의 무료 오픈소스입니다. DMG 버전은 백그라운드에서 새 버전을 받아 두었다가 <strong>재시작해서 업데이트</strong>(설정 → 정보)를 누르면 설치합니다. Homebrew로 설치했다면 <code>brew upgrade --cask clangnotch</code>로 업데이트할 수 있습니다.",
    "faq.q5": "아이폰 앱을 쓰면 맥 밖으로 어떤 데이터가 나가나요?",
    "faq.a5": "세션, 토큰, 대화 내용은 서버를 거치지 않고 Tailscale을 통해 맥과 아이폰 사이에서만 직접 오갑니다. 푸시 중계 서버에는 알림 숫자와 한도 비율만 전달되며 Apple APNs로 넘기는 즉시 메모리에서 지워집니다. 자세한 내용은 <a class=\"text-link\" href=\"privacy.html\">개인정보처리방침</a>에서 확인할 수 있습니다.",
    "foot.releases": "릴리스",
    "foot.privacy": "개인정보처리방침",
    "foot.support": "문의 / 이슈"
  };

  let currentLang = "en";

  function detectInitialLang() {
    const params = new URLSearchParams(window.location.search);
    const q = params.get("lang");
    if (q === "ko" || q === "en") return q;
    try {
      const saved = window.localStorage.getItem(STORAGE_KEY);
      if (saved === "ko" || saved === "en") return saved;
    } catch (_) {}
    const navLang = (navigator.language || "").toLowerCase();
    return navLang.startsWith("ko") ? "ko" : "en";
  }

  function applyLang(lang, persist) {
    currentLang = lang === "ko" ? "ko" : "en";
    const dict = currentLang === "ko" ? KO : EN;
    document.documentElement.lang = currentLang;

    if (dict[document.body.dataset.titleKey || ""]) {
      document.title = dict[document.body.dataset.titleKey];
    } else if (document.querySelector("title[data-i18n]")) {
      const key = document.querySelector("title[data-i18n]").getAttribute("data-i18n");
      if (dict[key]) document.title = dict[key];
    }

    document.querySelectorAll("[data-i18n]").forEach((el) => {
      if (el.tagName === "TITLE") return;
      const key = el.getAttribute("data-i18n");
      if (dict[key] !== undefined) el.textContent = dict[key];
    });

    document.querySelectorAll("[data-i18n-html]").forEach((el) => {
      const key = el.getAttribute("data-i18n-html");
      if (dict[key] !== undefined) el.innerHTML = dict[key];
    });

    document.querySelectorAll("[data-alt-en]").forEach((el) => {
      const val = el.getAttribute(currentLang === "ko" ? "data-alt-ko" : "data-alt-en");
      if (val) el.setAttribute("alt", val);
    });

    document.querySelectorAll("[data-src-en]").forEach((el) => {
      const val = el.getAttribute(currentLang === "ko" ? "data-src-ko" : "data-src-en");
      if (val && el.getAttribute("src") !== val) el.setAttribute("src", val);
    });

    document.querySelectorAll("[data-lang-block]").forEach((el) => {
      const show = el.getAttribute("data-lang-block") === currentLang;
      el.hidden = !show;
    });

    const toggle = document.getElementById("lang-toggle");
    if (toggle) {
      toggle.setAttribute("aria-pressed", String(currentLang === "ko"));
    }

    if (persist) {
      try {
        window.localStorage.setItem(STORAGE_KEY, currentLang);
      } catch (_) {}
    }
  }

  function setupCopy() {
    const btn = document.getElementById("copy-brew");
    const cmd = document.getElementById("brew-cmd");
    const status = document.getElementById("copy-status");
    if (!btn || !cmd) return;

    let timer = null;
    btn.addEventListener("click", async () => {
      const text = cmd.textContent.trim();
      let ok = false;
      if (navigator.clipboard && navigator.clipboard.writeText) {
        try {
          await navigator.clipboard.writeText(text);
          ok = true;
        } catch (_) {}
      }
      if (!ok) {
        const ta = document.createElement("textarea");
        ta.value = text;
        ta.setAttribute("readonly", "");
        ta.style.position = "fixed";
        ta.style.opacity = "0";
        document.body.appendChild(ta);
        ta.select();
        try {
          ok = document.execCommand("copy");
        } catch (_) {}
        ta.remove();
      }
      if (!ok) return;

      const labelSpan = btn.querySelector("span");
      const dict = currentLang === "ko" ? KO : EN;
      btn.classList.add("is-copied");
      if (labelSpan) labelSpan.textContent = dict["hero.copied"];
      if (status) status.textContent = dict["hero.copied"];

      if (timer) window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        const activeDict = currentLang === "ko" ? KO : EN;
        btn.classList.remove("is-copied");
        if (labelSpan) labelSpan.textContent = activeDict["hero.copy"];
        if (status) status.textContent = "";
      }, 2000);
    });
  }

  document.addEventListener("DOMContentLoaded", () => {
    applyLang(detectInitialLang(), false);

    const toggle = document.getElementById("lang-toggle");
    if (toggle) {
      toggle.addEventListener("click", () => {
        applyLang(currentLang === "ko" ? "en" : "ko", true);
      });
    }

    setupCopy();
  });
})();
