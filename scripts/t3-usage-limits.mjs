#!/usr/bin/env node
// Prints the usage limits of every account T3 Code tracks, read-only, from T3's own local server.
//
// Transport: POST /api/auth/websocket-ticket (Bearer session token) -> ws://<origin>/ws?orchestrationProtocol=2&wsTicket=...
// then one Effect-RPC request `server.getConfig` (scope orchestration:read). Nothing else is sent.
//
// The bearer token is a read-only session minted once with T3's own CLI and kept (0600) at
//   ~/Library/Application Support/usage-limits-bar/t3-session-token
// It is never printed. If it is missing, run the menu bar app once (it mints it), or:
//   ~/.t3/bin/t3 auth session issue --scope orchestration:read --label usage-limits-bar \
//     --subject usage-limits-bar --ttl 90d --token-only > <that file>
import fs from "node:fs";
import os from "node:os";

const home = os.homedir();
const runtime = JSON.parse(fs.readFileSync(`${home}/.t3/userdata/server-runtime.json`, "utf8"));
const token = fs
  .readFileSync(`${home}/Library/Application Support/usage-limits-bar/t3-session-token`, "utf8")
  .trim();

const ticketRes = await fetch(`${runtime.origin}/api/auth/websocket-ticket`, {
  method: "POST",
  headers: { authorization: `Bearer ${token}` },
});
if (!ticketRes.ok) {
  console.error(`websocket-ticket failed: HTTP ${ticketRes.status}`);
  process.exit(1);
}
const { ticket } = await ticketRes.json();

const wsUrl = `${runtime.origin.replace(/^http/, "ws")}/ws?orchestrationProtocol=2&wsTicket=${encodeURIComponent(ticket)}`;
const config = await new Promise((resolve, reject) => {
  const ws = new WebSocket(wsUrl);
  const timer = setTimeout(() => reject(new Error("timeout")), 15000);
  ws.onopen = () =>
    ws.send(JSON.stringify({ _tag: "Request", id: "1", tag: "server.getConfig", payload: {}, headers: [] }));
  ws.onmessage = (e) => {
    const msg = JSON.parse(String(e.data));
    if (msg._tag !== "Exit" || msg.requestId !== "1") return;
    clearTimeout(timer);
    ws.close();
    msg.exit?._tag === "Success" ? resolve(msg.exit.value) : reject(new Error(JSON.stringify(msg.exit).slice(0, 300)));
  };
  ws.onerror = (e) => reject(new Error(e.message ?? "websocket error"));
});

const plan = (auth) => {
  const raw = auth?.type && auth.type.includes(" ") ? auth.type : auth?.label ?? auth?.type;
  return raw?.replace(/ Subscription$/, "").replace(/^Claude /, "");
};

const accounts = (config.providers ?? [])
  .filter((p) => p.enabled && p.usageLimits?.windows?.length)
  .map((p, i) => ({ p, i }))
  .sort((a, b) => (a.p.driver === "codex") - (b.p.driver === "codex") || a.i - b.i)
  .map(({ p }) => ({
    provider: p.driver,
    instanceId: p.instanceId,
    accountLabel: p.displayName,
    plan: plan(p.auth),
    checkedAt: p.usageLimits.checkedAt,
    limits: p.usageLimits.windows.map((w) => ({
      label: w.label,
      percentLeft: Math.max(0, Math.min(100, 100 - w.usedPercent)),
      resetsAt: w.resetsAt ?? null,
    })),
  }));

console.log(JSON.stringify(accounts, null, 2));
