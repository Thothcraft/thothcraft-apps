// Thothcraft Edge — background service worker.
//
// Bridges Chrome to thothd over native messaging. The daemon owns all
// credentials and sensing; this worker only:
//   * relays ping/status/api_request frames (popup + future consumers),
//   * reports browser context (active tab domain+title, window focus,
//     idle state) as `observe` frames the daemon ingests into the timeline.

const HOST = "com.thothcraft.daemon";
const FLUSH_MS = 30_000;
const STATUS_TTL_MS = 5_000;

let port = null;
let nextId = 1;
const pending = new Map();
const queue = [];
let lastStatus = { ok: false, error: "daemon not queried yet" };
let lastStatusAt = 0;
let collecting = true;
let lastReported = null;

chrome.storage.local.get({ collecting: true }, (v) => {
  collecting = v.collecting;
});
chrome.storage.onChanged.addListener((changes) => {
  if (changes.collecting) collecting = changes.collecting.newValue;
});

function connect() {
  if (port) return port;
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener((reply) => {
    const entry = pending.get(reply.id);
    if (entry) {
      pending.delete(reply.id);
      entry(reply);
    }
  });
  port.onDisconnect.addListener(() => {
    const error = chrome.runtime.lastError?.message || "daemon disconnected";
    for (const resolve of pending.values()) {
      resolve({ ok: false, error });
    }
    pending.clear();
    port = null;
  });
  return port;
}

// Serializes requests: the daemon replies in order on its socket and echoes
// each frame's id, so correlation stays correct even if a caller pipelines.
function send(frame, timeoutMs = 15_000) {
  return new Promise((resolve) => {
    const id = nextId++;
    pending.set(id, resolve);
    try {
      connect().postMessage({ ...frame, id });
    } catch (e) {
      pending.delete(id);
      resolve({ ok: false, error: String(e) });
      return;
    }
    setTimeout(() => {
      if (pending.delete(id)) {
        resolve({ ok: false, error: "daemon reply timed out" });
      }
    }, timeoutMs);
  });
}

async function daemonStatus() {
  if (Date.now() - lastStatusAt < STATUS_TTL_MS) return lastStatus;
  const ping = await send({ type: "ping" });
  lastStatus = ping.ok ? await send({ type: "status" }) : ping;
  lastStatusAt = Date.now();
  return lastStatus;
}

function domainOf(url) {
  try {
    const { hostname, protocol } = new URL(url);
    if (!protocol.startsWith("http")) return null;
    return hostname;
  } catch {
    return null;
  }
}

function observeTab(tab) {
  if (!collecting || !tab) return;
  const domain = domainOf(tab.url || "");
  if (!domain) return;
  const key = `${domain}|${tab.title || ""}`;
  if (key === lastReported) return;
  lastReported = key;
  queue.push({
    kind: "browser",
    label: `Browser: ${domain}`,
    detail: (tab.title || "").slice(0, 400),
  });
}

async function flush() {
  if (!queue.length) return;
  const batch = queue.splice(0, queue.length);
  const reply = await send({ type: "observe", observations: batch });
  if (!reply.ok) queue.unshift(...batch); // keep for next pass
}

chrome.tabs.onActivated.addListener(async ({ tabId }) => {
  try {
    observeTab(await chrome.tabs.get(tabId));
  } catch { /* tab closed mid-event */ }
});
chrome.tabs.onUpdated.addListener((_id, change, tab) => {
  if (tab.active && change.status === "complete") observeTab(tab);
});
chrome.windows.onFocusChanged.addListener(async (windowId) => {
  if (windowId === chrome.windows.WINDOW_ID_NONE) return;
  const [tab] = await chrome.tabs.query({ active: true, windowId });
  observeTab(tab);
});
chrome.idle.onStateChanged.addListener((state) => {
  if (!collecting) return;
  queue.push({
    kind: "browser",
    label: state === "active" ? "Browser active" : `Browser ${state}`,
  });
});
chrome.idle.setDetectionInterval(60);

chrome.alarms.create("flush", { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === "flush") flush();
});

// Popup RPC surface.
chrome.runtime.onMessage.addListener((message, _sender, respond) => {
  if (message?.type === "status") {
    daemonStatus().then(respond);
    return true;
  }
  if (message?.type === "api_request") {
    send({ type: "api_request", ...message.request }).then(respond);
    return true;
  }
  return false;
});
