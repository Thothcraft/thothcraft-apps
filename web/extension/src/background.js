/**
 * Thothcraft Companion — service worker.
 *
 * Digital sensor + Edge Brain bridge:
 *   - tracks the active tab into timeline observations (digital sensing)
 *   - batches observations to POST /v1/local/timeline/observations
 *   - polls the unified timeline + room state for contextual notifications
 *   - forwards downloaded documents to the knowledge base (/v2/files)
 *   - answers every sidebar request (chat, memory, tasks, automation)
 */

import {
  EdgeBrainClient,
  EdgeBrainError,
  normalizeEndpoint,
} from "./lib/edge-client.js";
import { ActivityTracker, toWireObservation } from "./lib/tracker.js";
import { describePlan } from "./lib/automation.js";
import {
  getSettings,
  getSession,
  putSession,
  clearSession,
  spoolPush,
  spoolDrain,
  spoolClear,
  recordAnalytics,
  getState,
  setState,
  analyticsDays,
} from "./lib/store.js";

const FLUSH_ALARM = "thoth-spool-flush";
const POLL_ALARM = "thoth-context-poll";
const IDLE_SECONDS = 90;
const TEXT_FILE_RE =
  /\.(txt|md|markdown|csv|tsv|json|jsonl|log|xml|yaml|yml|html|py|js|ts|sql|sh|c|cpp|h|ino|toml)$/i;
const KB_MAX_BYTES = 50_000;

let tracker = null;
let settings = null;

// --------------------------------------------------------------------------
// Edge Brain access
// --------------------------------------------------------------------------

function client() {
  if (!settings)
    throw new EdgeBrainError(
      "malformed",
      "Extension settings are not loaded yet",
    );
  return new EdgeBrainClient(settings.endpoint);
}

async function token({ refresh = false } = {}) {
  if (!refresh) {
    const cached = await getSession();
    if (cached) return cached;
  }
  settings = settings || (await getSettings());
  if (!settings.accessKey) {
    throw new EdgeBrainError(
      "credentials",
      "Set the Edge Brain access key in extension options",
    );
  }
  const fresh = await client().session(settings.accessKey);
  await putSession(fresh);
  return fresh;
}

/** Run an authed call; on 401 the session is re-minted once. */
async function authed(fn) {
  try {
    return await fn(await token());
  } catch (err) {
    if (
      err instanceof EdgeBrainError &&
      err.kind === "credentials" &&
      settings?.accessKey
    ) {
      await clearSession();
      return await fn(await token({ refresh: true }));
    }
    throw err;
  }
}

async function status() {
  try {
    const s = settings || (await getSettings());
    normalizeEndpoint(s.endpoint);
    const health = await client().health();
    const hasKey = Boolean(s.accessKey || s.timelineKey);
    return {
      ok: true,
      connected: hasKey,
      profile: health.profile,
      endpoint: s.endpoint,
    };
  } catch (err) {
    return { ok: false, connected: false, error: err.message };
  }
}

// --------------------------------------------------------------------------
// Digital activity sensing
// --------------------------------------------------------------------------

function rebuildTracker(s) {
  tracker = new ActivityTracker({
    device: s.deviceName || "chrome",
    allowlist: (s.domainAllowlist || "")
      .split(/[\s,]+/)
      .map((d) => d.trim().toLowerCase())
      .filter(Boolean),
    recordTitles: s.recordTitles !== false,
  });
}

async function closeSegment(segment) {
  if (!segment) return;
  await recordAnalytics(segment.category, segment.duration_s);
  if (settings?.sensing === false) return;
  await spoolPush([toWireObservation(segment)]);
  const pending = await spoolDrain();
  if (pending.length >= 20) await flushSpool();
}

async function flushSpool() {
  const pending = await spoolDrain();
  if (!pending.length) return { stored: 0, pending: 0 };
  const s = settings || (await getSettings());
  try {
    // A dedicated ingest key makes this a write-only collector (the macOS
    // collector model) — no session needed. Without one we send as the
    // signed-in account.
    const result = s.timelineKey
      ? await client().ingestObservations(
          { timelineKey: s.timelineKey },
          pending.slice(0, 500),
        )
      : await authed((tok) =>
          client().ingestObservations({ token: tok }, pending.slice(0, 500)),
        );
    await spoolClear(Math.min(pending.length, 500));
    return {
      stored: result.stored ?? 0,
      pending: Math.max(0, pending.length - 500),
    };
  } catch (err) {
    console.warn("thoth: spool flush failed", err.message);
    return { stored: 0, pending: pending.length, error: err.message };
  }
}

async function activeTab() {
  const [tab] = await chrome.tabs.query({
    active: true,
    lastFocusedWindow: true,
  });
  return tab;
}

async function sense(tab) {
  if (!tracker) return;
  const segment = tracker.focus(tab);
  await closeSegment(segment);
}

// --------------------------------------------------------------------------
// Contextual notifications — reports + room events
// --------------------------------------------------------------------------

async function notify(title, message, id) {
  if (settings?.notifications === false) return;
  await chrome.notifications.create(id || `thoth-${Date.now()}`, {
    type: "basic",
    iconUrl: "icons/icon128.png",
    title,
    message: (message || "").slice(0, 250),
  });
}

async function pollContext() {
  try {
    // Newly completed Edge context reports → notify the summary.
    const timeline = await authed((tok) =>
      client().timeline(tok, { minutes: 30 }),
    );
    const lastReport = await getState("lastReportStart");
    const fresh = (timeline.reports || []).filter(
      (r) =>
        r.status === "completed" && r.summary && r.start > (lastReport || ""),
    );
    if (fresh.length) {
      const newest = fresh[fresh.length - 1];
      await setState("lastReportStart", newest.start);
      if (lastReport !== undefined) {
        // never spam on first poll
        await notify("Thoth context report", newest.summary, "thoth-report");
      }
    }
    // Room occupancy transitions → notify.
    const rooms = await authed((tok) => client().rooms(tok));
    const previous = (await getState("roomState")) || {};
    const next = {};
    for (const room of rooms.rooms || []) {
      const doc = room.room || {};
      const state = roomStateOf(doc);
      next[room.device_id] = state;
      if (previous[room.device_id] && previous[room.device_id] !== state) {
        const name = doc.name || room.device_name || "Room";
        await notify(
          name,
          state === "occupied" ? "Occupied" : "Now empty",
          `thoth-room-${room.device_id}`,
        );
      }
    }
    await setState("roomState", next);
  } catch (err) {
    console.warn("thoth: context poll failed", err.message);
  }
}

function roomStateOf(doc) {
  const occupancy = doc.occupancy ?? doc.occupied;
  if (typeof occupancy === "number")
    return occupancy > 0.5 ? "occupied" : "empty";
  if (occupancy === true || occupancy === "occupied") return "occupied";
  return "empty";
}

// --------------------------------------------------------------------------
// Page context helpers (via the content script)
// --------------------------------------------------------------------------

async function pageExtract(tabId) {
  try {
    const [result] = await chrome.scripting.executeScript({
      target: { tabId },
      func: extractPageText,
    });
    return result?.result || null;
  } catch {
    return null; // restricted page (chrome://, store, pdf viewer…)
  }
}

// Injected into the page — must stay self-contained (no module scope).
function extractPageText() {
  const clone = document.body ? document.body.cloneNode(true) : null;
  let text = "";
  if (clone) {
    for (const node of clone.querySelectorAll(
      "script,style,noscript,svg,nav,footer,header,aside",
    )) {
      node.remove();
    }
    text = (clone.innerText || "").replace(/\s+\n/g, "\n").trim();
  }
  return {
    title: document.title || "",
    url: location.href,
    selection: String(window.getSelection?.() || "").slice(0, 8000),
    text: text.slice(0, 12000),
  };
}

function pageContextBlock(page) {
  if (!page) return "";
  const parts = [
    `Current webpage: ${page.title || page.url}`,
    `URL: ${page.url}`,
  ];
  if (page.selection) parts.push(`Selected text:\n${page.selection}`);
  if (page.text)
    parts.push(`Page content (excerpt):\n${page.text.slice(0, 6000)}`);
  return `${parts.join("\n")}\n\n`;
}

// --------------------------------------------------------------------------
// Knowledge base upload for downloaded documents
// --------------------------------------------------------------------------

async function onDownloadChanged(delta) {
  if (!delta.state || delta.state.current !== "complete") return;
  try {
    const item = await chrome.downloads
      .search({ id: delta.id })
      .then((r) => r[0]);
    if (!item || !TEXT_FILE_RE.test(item.filename || "")) return;
    if (item.fileSize > KB_MAX_BYTES || !/^https?:/i.test(item.url || ""))
      return;
    const response = await fetch(item.url);
    if (!response.ok) return;
    const text = await response.text();
    const name = (item.filename.split(/[\\/]/).pop() || "document.txt").slice(
      0,
      255,
    );
    await authed((tok) => client().uploadChatFile(tok, { name, text }));
    await spoolPush([
      {
        id: `chrome:${item.id}:${Date.now()}`,
        ts: new Date().toISOString(),
        kind: "digital",
        device: settings?.deviceName || "chrome",
        label: `Sent ${name} to the knowledge base`,
        source_id: "chrome.download",
      },
    ]);
    await notify("Knowledge base", `${name} sent to Edge Brain`);
  } catch (err) {
    console.warn("thoth: document aggregation failed", err.message);
  }
}

// --------------------------------------------------------------------------
// Browser automation executor (user-approved plans only)
// --------------------------------------------------------------------------

async function runAutomation(plan) {
  const results = [];
  // The workflow gets its own tab so it never hijacks what the user reads.
  const tab = await chrome.tabs.create({ active: false });
  const step = async (fn, args, timeout = 15_000) => {
    const [out] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: fn,
      args,
    });
    return out?.result;
  };
  const waitLoaded = async () => {
    for (let i = 0; i < 60; i++) {
      const t = await chrome.tabs.get(tab.id);
      if (t?.status === "complete") return;
      await new Promise((r) => setTimeout(r, 500));
    }
  };
  try {
    for (const s of plan.steps) {
      switch (s.op) {
        case "goto":
          await chrome.tabs.update(tab.id, { url: s.url });
          await waitLoaded();
          results.push({ op: "goto", url: s.url });
          break;
        case "wait":
          if (s.ms) {
            await new Promise((r) => setTimeout(r, s.ms));
          } else {
            const found = await step(domWaitFor, [
              s.selector,
              Math.min(s.timeout || 10_000, 30_000),
            ]);
            if (!found)
              results.push({ op: "wait", selector: s.selector, timeout: true });
          }
          break;
        case "click":
          results.push({
            op: "click",
            ...(await step(domClick, [s.selector])),
          });
          break;
        case "type":
          results.push({
            op: "type",
            ...(await step(domType, [s.selector, s.value, s.clear !== false])),
          });
          break;
        case "press":
          results.push({
            op: "press",
            ...(await step(domPress, [s.selector, s.key])),
          });
          break;
        case "scroll":
          results.push({
            op: "scroll",
            ...(await step(domScroll, [s.selector, s.x, s.y])),
          });
          break;
        case "extract":
          results.push({
            op: "extract",
            value: await step(domExtract, [s.selector, s.attr]),
          });
          break;
        case "shot":
          results.push({
            op: "shot",
            dataUrl: await chrome.tabs.captureVisibleTab(tab.windowId),
          });
          break;
      }
    }
    results.push({ op: "done", description: describePlan(plan) });
    return { ok: true, results, tabId: tab.id };
  } catch (err) {
    return { ok: false, error: err.message, results, tabId: tab.id };
  }
}

// Functions injected into the automation tab (self-contained).
function domWaitFor(selector, timeoutMs) {
  return new Promise((resolve) => {
    const deadline = Date.now() + timeoutMs;
    const check = () => {
      if (document.querySelector(selector)) return resolve(true);
      if (Date.now() > deadline) return resolve(false);
      setTimeout(check, 250);
    };
    check();
  });
}
function domClick(selector) {
  const el = document.querySelector(selector);
  if (!el) return { ok: false, error: `no element ${selector}` };
  el.scrollIntoView({ block: "center" });
  el.click();
  return { ok: true };
}
function domType(selector, value, clear) {
  const el = document.querySelector(selector);
  if (!el) return { ok: false, error: `no element ${selector}` };
  el.focus();
  if (clear && "value" in el) el.value = "";
  const prop = "value" in el ? "value" : "textContent";
  el[prop] = clear ? value : (el[prop] || "") + value;
  el.dispatchEvent(new Event("input", { bubbles: true }));
  el.dispatchEvent(new Event("change", { bubbles: true }));
  return { ok: true };
}
function domPress(selector, key) {
  const el = selector
    ? document.querySelector(selector)
    : document.activeElement;
  if (!el) return { ok: false, error: "nothing to press on" };
  for (const type of ["keydown", "keypress", "keyup"]) {
    el.dispatchEvent(new KeyboardEvent(type, { key, bubbles: true }));
  }
  return { ok: true };
}
function domScroll(selector, x, y) {
  if (selector) {
    document.querySelector(selector)?.scrollIntoView({ block: "center" });
  } else {
    window.scrollBy(x || 0, y || 600);
  }
  return { ok: true };
}
function domExtract(selector, attr) {
  const read = (el) =>
    (attr
      ? el.getAttribute(attr)
      : el.innerText || el.textContent || ""
    ).trim();
  if (selector) {
    return [...document.querySelectorAll(selector)]
      .slice(0, 50)
      .map(read)
      .join("\n")
      .slice(0, 12000);
  }
  return (document.body?.innerText || "").slice(0, 12000);
}

// --------------------------------------------------------------------------
// Sidebar message API
// --------------------------------------------------------------------------

const api = {
  status: () => status(),
  settings: () => getSettings(),
  health: async () => {
    settings = settings || (await getSettings());
    return client().health();
  },

  page: async () => {
    const tab = await activeTab();
    if (!tab) return null;
    return {
      tabId: tab.id,
      ...((await pageExtract(tab.id)) || { title: tab.title, url: tab.url }),
    };
  },

  chat: async ({ text, withPage, context, fileIds, reasoningEffort }) => {
    const s = settings || (await getSettings());
    let body = text;
    if (withPage ?? s.autoAttachPage) {
      const tab = await activeTab();
      if (tab) body = pageContextBlock(await pageExtract(tab.id)) + text;
    }
    return authed((tok) =>
      client().sendMessage(tok, {
        text: body,
        context,
        fileIds,
        reasoningEffort,
      }),
    );
  },

  history: async () => authed((tok) => client().messages(tok, { limit: 30 })),

  timeline: async ({ minutes }) =>
    authed((tok) => client().timeline(tok, { minutes })),

  memories: async ({ limit }) =>
    authed((tok) => client().memories(tok, { limit })),

  saveMemory: async ({ scope }) => {
    const tab = await activeTab();
    const page = tab ? await pageExtract(tab.id) : null;
    const text =
      (scope === "selection"
        ? page?.selection
        : page?.text || page?.title || tab?.title || tab?.url) || "";
    const doc = await authed((tok) =>
      client().createMemory(tok, {
        content: `${page?.title || "Web page"}\n${page?.url || ""}\n\n${text.slice(0, 4000)}`,
        category: "interesting",
        visibility: "private",
        source: "browser_extension",
        metadata: {
          url: page?.url || tab?.url,
          title: page?.title || tab?.title,
        },
      }),
    );
    await spoolPush([
      {
        id: `chrome:memory:${Date.now()}`,
        ts: new Date().toISOString(),
        kind: "digital",
        device: settings?.deviceName || "chrome",
        label: `Saved ${page?.title || "a page"} to memory`,
        source_id: "chrome.memory",
      },
    ]);
    return doc;
  },

  delegate: async ({ prompt, scope }) => {
    const tab = await activeTab();
    const page = tab ? await pageExtract(tab.id) : null;
    const inputs = [];
    const inputText = scope === "selection" ? page?.selection : page?.text;
    if (inputText)
      inputs.push({
        name: `${(page?.title || "page").slice(0, 120)}.txt`,
        text: inputText.slice(0, 50000),
      });
    const result = await authed((tok) =>
      client().runLocalTask(tok, { prompt, inputs }),
    );
    await notify(
      "Thoth task finished",
      (result.content || "").slice(0, 200),
      "thoth-task",
    );
    return result;
  },

  tabs: async () => {
    const tabs = await chrome.tabs.query({ currentWindow: true });
    return tabs
      .filter((t) => /^https?:/.test(t.url || ""))
      .map((t) => ({ id: t.id, title: t.title, url: t.url, active: t.active }));
  },

  crossTab: async ({ prompt }) => {
    const tabs = await api.tabs();
    const extracts = [];
    for (const t of tabs.slice(0, 8)) {
      const page = await pageExtract(t.id);
      extracts.push(
        `## ${page?.title || t.title}\n${t.url}\n${(page?.text || "").slice(0, 3000)}`,
      );
    }
    const body = `${prompt}\n\nOpen tabs (${extracts.length}):\n\n${extracts.join("\n\n")}`;
    return authed((tok) =>
      client().sendMessage(tok, { text: body.slice(0, 50000) }),
    );
  },

  sendDocument: async () => {
    const tab = await activeTab();
    const page = tab ? await pageExtract(tab.id) : null;
    if (!page?.text)
      throw new EdgeBrainError("unavailable", "No readable page content");
    const name = `${(page.title || "page").replace(/[^\w.-]+/g, "_").slice(0, 80)}.txt`;
    return authed((tok) =>
      client().uploadChatFile(tok, { name, text: page.text }),
    );
  },

  rooms: async () => authed((tok) => client().rooms(tok)),
  devices: async () => authed((tok) => client().devices(tok)),
  actuate: async ({ deviceId, actuatorId, command }) =>
    authed((tok) => client().actuate(tok, deviceId, actuatorId, command)),

  transcribe: async ({ audio }) => {
    const blob = new Blob([new Uint8Array(audio)], { type: "audio/webm" });
    return authed((tok) => client().transcribe(tok, blob));
  },
  speak: async ({ text }) => {
    const wav = await authed((tok) => client().speak(tok, text));
    // Service workers cannot play audio — hand bytes back to the panel.
    return { wav: Array.from(new Uint8Array(wav)) };
  },

  analytics: async ({ days }) => analyticsDays(days),
  automation: async ({ plan }) => runAutomation(plan),
  flush: () => flushSpool(),

  settingsSaved: async () => {
    settings = await getSettings();
    rebuildTracker(settings);
    await clearSession();
    return { ok: true };
  },
};

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  const fn = api[message?.type];
  if (!fn) return false;
  fn(message)
    .then((data) => sendResponse({ ok: true, data }))
    .catch((err) =>
      sendResponse({
        ok: false,
        error: err.message,
        kind: err.kind || "unavailable",
      }),
    );
  return true; // async
});

// --------------------------------------------------------------------------
// Context menus, commands, events
// --------------------------------------------------------------------------

const MENUS = [
  ["thoth-ask", "Ask Thoth about this", ["selection", "page"]],
  ["thoth-memory", "Save to Thoth memory", ["selection", "page"]],
  ["thoth-delegate", "Delegate to a Thoth agent", ["selection", "page"]],
  ["thoth-kb", "Send page to knowledge base", ["page", "document"]],
];

chrome.runtime.onInstalled.addListener(async () => {
  chrome.contextMenus.removeAll();
  for (const [id, title, contexts] of MENUS) {
    chrome.contextMenus.create({ id, title, contexts });
  }
  await chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });
  chrome.idle.setDetectionInterval(IDLE_SECONDS);
  chrome.alarms.create(FLUSH_ALARM, { periodInMinutes: 1 });
  chrome.alarms.create(POLL_ALARM, { periodInMinutes: 5 });
  settings = await getSettings();
  rebuildTracker(settings);
});

chrome.runtime.onStartup.addListener(async () => {
  settings = await getSettings();
  rebuildTracker(settings);
});

chrome.contextMenus.onClicked.addListener(async (info) => {
  const [panelOpen] = chrome.sidePanel?.open
    ? await Promise.allSettled([
        chrome.sidePanel.open({ windowId: (await activeTab())?.windowId }),
      ])
    : [null];
  switch (info.menuItemId) {
    case "thoth-ask":
      chrome.runtime
        .sendMessage({ type: "panel:ask", selection: info.selectionText || "" })
        .catch(() => {});
      break;
    case "thoth-memory":
      api
        .saveMemory({ scope: info.selectionText ? "selection" : "page" })
        .catch(console.warn);
      break;
    case "thoth-delegate":
      chrome.runtime
        .sendMessage({
          type: "panel:delegate",
          selection: info.selectionText || "",
        })
        .catch(() => {});
      break;
    case "thoth-kb":
      api
        .sendDocument()
        .then(() => notify("Knowledge base", "Page sent to Edge Brain"))
        .catch(console.warn);
      break;
  }
  void panelOpen;
});

chrome.commands.onCommand.addListener(async (command) => {
  if (command === "ask-thoth") {
    const tab = await activeTab();
    if (tab?.windowId) await chrome.sidePanel.open({ windowId: tab.windowId });
  } else if (command === "save-page-memory") {
    await api.saveMemory({ scope: "page" }).catch(console.warn);
    await notify("Thoth memory", "Page saved to memory");
  }
});

chrome.tabs.onActivated.addListener(async ({ tabId }) => {
  try {
    await sense(await chrome.tabs.get(tabId));
  } catch {
    /* tab gone */
  }
});

chrome.tabs.onUpdated.addListener(async (tabId, changeInfo, tab) => {
  if (!tracker?.active || tabId !== tracker.active.tabId) return;
  if (changeInfo.status === "complete" || changeInfo.title || changeInfo.url) {
    await closeSegment(tracker.update(tab));
  }
});

chrome.windows.onFocusChanged.addListener(async (windowId) => {
  if (windowId === chrome.windows.WINDOW_ID_NONE) {
    await closeSegment(tracker?.idle());
  } else {
    await sense(await activeTab());
  }
});

chrome.idle.onStateChanged.addListener(async (state) => {
  if (state !== "active") await closeSegment(tracker?.idle());
});

chrome.downloads.onChanged.addListener(onDownloadChanged);

chrome.alarms.onAlarm.addListener(async (alarm) => {
  if (alarm.name === FLUSH_ALARM) await flushSpool();
  else if (alarm.name === POLL_ALARM) await pollContext();
});

// Top-level init — does not rely on onInstalled firing (alarms.create with an
// existing name just replaces; context menus are install-scoped so they stay
// there). Covers missed install events and every service-worker wake.
chrome.idle.setDetectionInterval(IDLE_SECONDS);
chrome.alarms.create(FLUSH_ALARM, { periodInMinutes: 1 });
chrome.alarms.create(POLL_ALARM, { periodInMinutes: 5 });
getSettings().then((s) => {
  settings = s;
  if (!tracker) rebuildTracker(s);
});
