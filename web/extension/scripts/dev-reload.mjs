#!/usr/bin/env node
/**
 * dev-reload — force Chrome to pick up edited extension sources.
 *
 * Chrome caches the unpacked service worker's compiled script; restarting
 * the browser does NOT reliably re-read files. `chrome.runtime.reload()`
 * is the only deterministic refresh — this script drives it over CDP and
 * then wakes the new worker (it sleeps until the first event).
 *
 * Usage:
 *   node scripts/dev-reload.mjs [cdp-port]        # default 9222
 */

const PORT = Number(process.argv[2] || 9222);
const PANEL = "src/sidepanel/panel.html";

const list = () => fetch(`http://127.0.0.1:${PORT}/json`).then((r) => r.json());

function connect(target) {
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  const pending = new Map();
  let seq = 0;
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) {
      pending.get(m.id)(m);
      pending.delete(m.id);
    }
  };
  const ready = new Promise((r) => (ws.onopen = r));
  const call = (method, params = {}) =>
    new Promise((res) => {
      const i = ++seq;
      pending.set(i, res);
      ws.send(JSON.stringify({ id: i, method, params }));
    });
  const evalJs = (expression) =>
    call("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    }).then((r) => r.result?.result?.value);
  return { ws, call, evalJs, ready };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function findSW() {
  const targets = await list();
  return targets.find(
    (t) => t.type === "service_worker" && t.url.includes("background.js"),
  );
}

async function wakeSW() {
  // Any extension page or tab event re-arms the worker; a panel tab both
  // wakes it and leaves a usable preview open.
  const targets = await list();
  const sw = await findSW();
  if (sw) {
    const c = connect(sw);
    await c.ready;
    await c.evalJs(
      `chrome.tabs.create({url: chrome.runtime.getURL("${PANEL}"), active:true}).then(t=>t.id)`,
    ).catch(() => {});
    c.ws.close();
    return;
  }
  // No worker yet — poke an existing page to fire tab events.
  const page = targets.find((t) => t.type === "page" && /^https?:/.test(t.url));
  if (page) {
    const c = connect(page);
    await c.ready;
    await c.evalJs(`location.reload()`).catch(() => {});
    c.ws.close();
  }
}

// The worker sleeps between events; any extension page can send reload().
const targets = await list();
const driver =
  (await findSW()) ||
  targets.find((t) => t.type === "page" && t.url.startsWith("chrome-extension://"));
if (!driver) {
  console.error("no extension worker or page found on CDP", PORT);
  process.exit(1);
}
const c = connect(driver);
await c.ready;
c.evalJs(`chrome.runtime.reload()`).catch(() => {});
c.ws.close();

let fresh = null;
for (let i = 0; i < 20 && !fresh; i++) {
  await sleep(700);
  fresh = await findSW();
}
if (!fresh) {
  await wakeSW();
  for (let i = 0; i < 20 && !fresh; i++) {
    await sleep(700);
    fresh = await findSW();
  }
}
console.log(fresh ? "extension reloaded — new worker up" : "reload sent; worker not up yet");
process.exit(0);
