#!/usr/bin/env python3
"""Runs the push relay's Worker in node with a made-up key: the Mac names it sends on to Apple."""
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
for (const name of [undefined, null, 5, { a: 1 }]) assert.deepEqual(await start(name), { status: 422, name: undefined });
"""
subprocess.run([node, "--input-type=module", "-e", check, (root / "PushRelay/src/index.js").as_uri()], check=True)
print("push relay checks: ok")
