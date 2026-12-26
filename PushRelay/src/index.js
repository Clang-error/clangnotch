// Signs and forwards ClangNotch Mobile's pushes for Macs without the APNs key. Stores nothing.
// The payloads are built here from checked numbers, so no caller can put text of its own on a phone.

const APP_TOPIC = "com.clangerror.ClangNotchMobile";
const ACTIVITY_TOPIC = `${APP_TOPIC}.push-type.liveactivity`;
const AGENTS = ["claude", "codex", "gemini"];
const AGENT_NAMES = { claude: "Claude", codex: "Codex", gemini: "Gemini" };
const COUNTS = ["claude", "codex", "gemini", "asking", "shells", "subagents"];
const USAGES = ["claudeUsage", "codexUsage", "geminiUsage"];
const USAGE_FIELDS = ["five", "fiveTier", "week", "weekTier", "fiveAt", "weekAt"];

export default {
  async fetch(request, env) {
    if (request.method !== "POST" || new URL(request.url).pathname !== "/push") {
      return new Response("Not found", { status: 404 });
    }
    // A web page could otherwise make its visitors' browsers post here from many addresses.
    if (request.headers.has("origin") || !(request.headers.get("content-type") ?? "").startsWith("application/json")) {
      return new Response("Not found", { status: 404 });
    }
    if (!(await env.PER_IP.limit({ key: ipKey(request.headers.get("cf-connecting-ip") ?? "") })).success) {
      return reply(429, "TooManyRequests");
    }

    const text = await request.text();
    if (text.length > 8192) return reply(413, "TooLarge");
    let input;
    try {
      input = JSON.parse(text);
    } catch {
      return reply(400, "BadJSON");
    }
    let push;
    try {
      push = build(input, Math.floor(Date.now() / 1000));
    } catch (error) {
      return reply(422, error.message);
    }
    const token = input.token.toLowerCase();
    if (!(await env.PER_TOKEN.limit({ key: token })).success) return reply(429, "TooManyRequests");

    const headers = {
      authorization: `bearer ${await providerToken(env)}`,
      "apns-topic": push.topic,
      "apns-push-type": push.type,
      "apns-priority": String(push.priority),
    };
    if (push.collapseID) headers["apns-collapse-id"] = push.collapseID;
    const host = input.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com";
    const response = await fetch(`https://${host}/3/device/${token}`, {
      method: "POST",
      headers,
      body: JSON.stringify(push.body),
    });
    const reason = response.ok ? null : ((await response.json().catch(() => ({}))).reason ?? null);
    if (reason === "ExpiredProviderToken" || reason === "InvalidProviderToken") cached = null;
    console.log(JSON.stringify({ kind: input.kind, apns: response.status, reason }));
    return Response.json({ status: response.status, reason });
  },
};

function ipKey(ip) {
  return ip.includes(":") ? ip.split(":").slice(0, 4).join(":") : ip;
}

function reply(status, reason) {
  console.log(JSON.stringify({ refused: status, reason }));
  return Response.json({ status, reason }, { status });
}

function build(input, now) {
  if (typeof input !== "object" || input === null) throw new Error("BadInput");
  if (typeof input.token !== "string" || !/^[0-9a-f]{32,512}$/i.test(input.token)) throw new Error("BadToken");
  if (typeof input.sandbox !== "boolean") throw new Error("BadSandbox");
  if (input.priority !== 5 && input.priority !== 10) throw new Error("BadPriority");
  const ko = input.lang === "ko";
  const L = (korean, english) => (ko ? korean : english);

  switch (input.kind) {
    case "start": {
      const state = checkState(input.state, now);
      const quiet = state.claude + state.codex + state.gemini === 0 && state.asking === 0;
      return activity(input.priority, {
        timestamp: now,
        event: "start",
        "content-state": state,
        "attributes-type": "AgentActivityAttributes",
        attributes: { macName: cleanName(input.macName) },
        alert: { title: "ClangNotch", body: quiet ? L("사용량 표시 중", "Showing usage") : L("에이전트가 일하는 중", "Agents at work") },
        "input-push-token": 1,
        "stale-date": checkStale(input.staleDate, now),
      });
    }
    case "update": {
      const state = checkState(input.state, now);
      const aps = { timestamp: now, event: "update", "content-state": state, "stale-date": checkStale(input.staleDate, now) };
      if (input.alerting === true) {
        aps.alert = {
          title: L("답 대기", "Waiting for you"),
          body: L(`답을 기다리는 세션 ${state.asking}개`, `${state.asking} waiting for you`),
          sound: "default",
        };
      }
      return activity(input.priority, aps);
    }
    case "end":
      return activity(input.priority, { timestamp: now, event: "end", "content-state": checkState(input.state, now), "dismissal-date": now });
    case "reset": {
      const agent = input.agent;
      const minutes = input.minutes;
      if (!AGENTS.includes(agent)) throw new Error("BadAgent");
      if (!Number.isInteger(minutes) || minutes < 60 || minutes > 10080 || minutes % 60 !== 0) throw new Error("BadMinutes");
      const body =
        minutes === 300 ? L("5시간 한도 초기화.", "5-hour limit reset.")
        : minutes === 10080 ? L("주간 한도 초기화.", "Weekly limit reset.")
        : L(`${minutes / 60}시간 한도 초기화.`, `${minutes / 60}-hour limit reset.`);
      const id = `reset.${agent}.${minutes}`;
      return {
        topic: APP_TOPIC,
        type: "alert",
        priority: 10,
        collapseID: id,
        body: { aps: { alert: { title: AGENT_NAMES[agent], body }, sound: "default", "content-available": 1 }, reset: id },
      };
    }
    default:
      throw new Error("BadKind");
  }
}

function activity(priority, aps) {
  return { topic: ACTIVITY_TOPIC, type: "liveactivity", priority, body: { aps } };
}

function checkState(state, now) {
  if (typeof state !== "object" || state === null) throw new Error("BadState");
  const allowed = new Set([...COUNTS, ...USAGES, "since", "macBattery", "macPlugged", "macCharging", "done", "todayDone", "todayMinutes", "lastDone", "keepsAwake"]);
  for (const key of Object.keys(state)) if (!allowed.has(key)) throw new Error("BadStateKey");
  const out = {};
  for (const key of COUNTS) out[key] = int(state[key], 0, 10000, key);
  if (state.since != null) out.since = Math.min(int(state.since, 0, 2 ** 32, "since"), now);
  for (const key of USAGES) {
    const usage = state[key];
    if (usage == null) continue;
    if (typeof usage !== "object") throw new Error(`Bad ${key}`);
    for (const field of Object.keys(usage)) if (!USAGE_FIELDS.includes(field)) throw new Error(`Bad ${key}`);
    out[key] = {};
    for (const field of USAGE_FIELDS) if (usage[field] != null) out[key][field] = int(usage[field], 0, 10000, `${key}.${field}`);
  }
  if (state.macBattery != null) out.macBattery = int(state.macBattery, 0, 100, "macBattery");
  for (const key of ["macPlugged", "macCharging", "keepsAwake"]) {
    if (state[key] == null) continue;
    if (typeof state[key] !== "boolean") throw new Error(`Bad ${key}`);
    out[key] = state[key];
  }
  if (state.done != null) {
    if (!AGENTS.includes(state.done)) throw new Error("Bad done");
    out.done = state.done;
  }
  if (state.todayDone != null) out.todayDone = int(state.todayDone, 0, 10000, "todayDone");
  if (state.todayMinutes != null) out.todayMinutes = int(state.todayMinutes, 0, 100000, "todayMinutes");
  if (state.lastDone != null) out.lastDone = Math.min(int(state.lastDone, 0, 2 ** 32, "lastDone"), now);
  return out;
}

function int(value, min, max, name) {
  if (!Number.isInteger(value) || value < min || value > max) throw new Error(`Bad ${name}`);
  return value;
}

// The Mac sends its name as it is: control, bidi and invisible characters go, a joiner stays only
// inside an emoji, and the end is cut at 80 without splitting a character.
function cleanName(name) {
  if (typeof name !== "string") throw new Error("BadMacName");
  const visible = name
    .replace(/[\u0000-\u001f\u007f-\u009f\u200b\u200c\u200e\u200f\u2028-\u202e\u2060-\u206f\ufeff]/g, "")
    .replace(/(?<!\p{Extended_Pictographic}[\ufe0f\p{Emoji_Modifier}]?)\u200d|\u200d(?!\p{Extended_Pictographic})/gu, "");
  let cut = "";
  for (const { segment } of new Intl.Segmenter().segment(visible)) {
    if (cut.length + segment.length > 80) break;
    cut += segment;
  }
  return cut.trim() || "Mac";
}

function checkStale(value, now) {
  return Math.min(Math.max(int(value, 0, 2 ** 32, "staleDate"), now + 60), now + 3 * 3600);
}

let cached = null;

async function providerToken(env) {
  const now = Math.floor(Date.now() / 1000);
  if (cached && now - cached.at < 50 * 60) return cached.token;
  const pem = env.APNS_KEY.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const signing = `${base64url(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID }))}.${base64url(JSON.stringify({ iss: env.TEAM_ID, iat: now }))}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(signing));
  cached = { token: `${signing}.${base64url(new Uint8Array(signature))}`, at: now };
  return cached.token;
}

function base64url(input) {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
