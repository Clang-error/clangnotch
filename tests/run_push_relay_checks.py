#!/usr/bin/env python3
"""Runs the push relay's Worker in node with a made-up key: the Mac names and the states it sends on to Apple."""
import shutil
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent.parent
node = shutil.which("node")
assert node, "node is required to run the push relay's checks"
check = r"""
import assert from "node:assert/strict";
const { default: relay } = await import(process.argv[1]);

const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign"]);
const key = Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64");
const allow = { limit: async () => ({ success: true }) };
const env = { PER_IP: allow, PER_TOKEN: allow, APNS_KEY: key, APNS_KEY_ID: "KEY", TEAM_ID: "TEAM" };
let sent = null;
globalThis.fetch = async (url, options) => { sent = JSON.parse(options.body); return new Response(null, { status: 200 }); };
console.log = () => {};

async function start(macName) {
  sent = null;
  const now = Math.floor(Date.now() / 1000);
  const state = { claude: 1, codex: 0, gemini: 0, asking: 0, shells: 0, subagents: 0 };
  const input = { kind: "start", token: "ab".repeat(16), sandbox: false, priority: 10, lang: "ko", state, macName, staleDate: now + 600 };
  const request = new Request("https://relay.invalid/push", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(input),
  });
  const response = await relay.fetch(request, env);
  return { status: response.status, name: sent?.aps.attributes.macName };
}

const laptop = "\u{1f9d1}\u{1f3fd}\u200d\u{1f4bb}";
const heart = "\u2764\ufe0f\u200d\u{1f525}";
for (const [name, expected] of [
  ["Clang’s MacBook Pro", "Clang’s MacBook Pro"],
  [`${laptop} ${heart} Mac`, `${laptop} ${heart} Mac`],
  ["a\u200db\u202e\u200b\u0007c\ufeff", "abc"],
  [`\u200d${laptop}\u200d`, laptop],
  ["맥".repeat(81), "맥".repeat(80)],
  ["a".repeat(77) + laptop, "a".repeat(77)],
  ["", "Mac"],
  [" \u200b\u200d ", "Mac"],
]) {
  assert.deepEqual(await start(name), { status: 200, name: expected });
}
const base = { claude: 1, codex: 0, gemini: 0, asking: 1, shells: 0, subagents: 0 };
async function update(more, kind = "update") {
  sent = null;
  const now = Math.floor(Date.now() / 1000);
  const input = { kind, token: "ab".repeat(16), sandbox: false, priority: 10, lang: "ko", state: { ...base, ...more }, macName: "Mac", staleDate: now + 600 };
  const response = await relay.fetch(new Request("https://relay.invalid/push", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(input),
  }), env);
  return { status: response.status, reason: (await response.json()).reason, state: sent?.aps["content-state"] };
}
const passed = (state) => ({ status: 200, reason: null, state });
const refused = (reason) => ({ status: 422, reason, state: undefined });
const today = { todayDone: 32, todayMinutes: 261, lastDone: 1766550000 };
assert.deepEqual(await update({}), passed(base), "an older Mac's state");
for (const kind of ["start", "update", "end"]) assert.deepEqual(await update(today, kind), passed({ ...base, ...today }));
assert.deepEqual(await update({ todayDone: 0, lastDone: null }), passed({ ...base, todayDone: 0 }), "each by itself");
assert.deepEqual(await update({ todayDone: 10000, todayMinutes: 100000 }), passed({ ...base, todayDone: 10000, todayMinutes: 100000 }));
for (const key of ["macPlugged", "macCharging", "keepsAwake"]) {
  for (const good of [true, false]) assert.deepEqual(await update({ [key]: good }), passed({ ...base, [key]: good }));
  for (const bad of [1, "true", [true]]) assert.deepEqual(await update({ [key]: bad }), refused(`Bad ${key}`));
}
const ahead = await update({ lastDone: 2 ** 32 });
assert.ok(ahead.status === 200 && ahead.state.lastDone <= Date.now() / 1000, "not after now");
for (const [key, most] of [["todayDone", 10000], ["todayMinutes", 100000], ["lastDone", 2 ** 32]]) {
  for (const bad of [-1, most + 1, 1.5, "32", "secret-project", true, [1], { a: 1 }]) assert.deepEqual(await update({ [key]: bad }), refused(`Bad ${key}`));
}
for (const key of ["title", "project", "session", "userName", "lastTitle", "todayDone2"]) {
  assert.deepEqual(await update({ ...today, [key]: "secret-project" }), refused("BadStateKey"));
  assert.deepEqual(await update({ ...today, [key]: 1 }), refused("BadStateKey"));
}
for (const name of [undefined, null, 5, { a: 1 }]) assert.deepEqual(await start(name), { status: 422, name: undefined });
"""
subprocess.run([node, "--input-type=module", "-e", check, (root / "PushRelay/src/index.js").as_uri()], check=True)
print("push relay checks: ok")
