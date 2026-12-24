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
  attachBlock,
} from "./lib/edge-client.js";
import { createRouter } from "./lib/conn.js";
import { createCloudClient } from "./lib/cloud.js";
import {
  getAccount,
  getIdToken,
  isSignedIn,
  signIn,
  signOut,
} from "./lib/auth.js";
import { ActivityTracker, toWireObservation } from "./lib/tracker.js";
import { describePlan } from "./lib/automation.js";
import { automationTarget, parseGrants, updateGrants } from "./lib/tab-control.js";
import {
  getSettings,
  saveSettings,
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
const BROWSER_JOBS_ALARM = "thoth-browser-jobs";
const IDLE_SECONDS = 90;
const TEXT_FILE_RE =
  /\.(txt|md|markdown|csv|tsv|json|jsonl|log|xml|yaml|yml|html|py|js|ts|sql|sh|c|cpp|h|ino|toml)$/i;
const KB_MAX_BYTES = 50_000;

let tracker = null;
let settings = null;
let _directClient = null;

// --------------------------------------------------------------------------
// Connectivity — daemon → direct LAN → cloud relay → offline
// --------------------------------------------------------------------------

const router = createRouter({
  getSettings: async () => settings || (settings = await getSettings()),
  getIdToken,
  nativeSend: (host, msg) =>
    new Promise((resolve, reject) => {
      try {
        chrome.runtime.sendNativeMessage(host, msg, (reply) => {
          if (chrome.runtime.lastError)
            reject(new Error(chrome.runtime.lastError.message));
          else resolve(reply);
        });
      } catch (err) {
        reject(err);
      }
    }),
  // Route failover replays calls with fresh credentials for the new route.
  refreshToken: () => token(),
});

// Client facade: every method resolves the live route at call time, so all
// existing call sites work unchanged over daemon/relay/direct transports.
const METHOD_PASSTHROUGH = [
  "session",
  "health",
  "ingestObservations",
  "timeline",
  "sendMessage",
  "chatCompletions",
  "messages",
  "memories",
  "createMemory",
  "deleteMemory",
  "runLocalTask",
  "uploadChatFile",
  "rooms",
  "devices",
  "actuate",
  "transcribe",
  "speak",
  "browserJobNext",
  "browserJobResult",
];

function client() {
  const out = {};
  for (const name of METHOD_PASSTHROUGH) {
    out[name] = async (...args) => {
      const routed = await router.client();
      return routed[name](...args);
    };
  }
  return out;
}

// Direct-route client — session mint and health need a concrete endpoint.
async function direct() {
  const s = settings || (await getSettings());
  if (!_directClient || _directClient.endpoint !== s.endpoint) {
    _directClient = new EdgeBrainClient(s.endpoint);
  }
  return _directClient;
}

// --------------------------------------------------------------------------
// Auth — account Firebase token preferred, edge-local key session fallback
// --------------------------------------------------------------------------

async function token({ refresh = false } = {}) {
  // Daemon route: the daemon injects X-Api-Key itself and denies session
  // minting, so callers go out unauthenticated by design.
  const route = await router.resolve();
  if (route.route === "daemon") return "";
  if (await isSignedIn()) {
    try {
      return await getIdToken();
    } catch (err) {
      if (err.kind !== "auth") throw err;
      // Fall through to the edge-local key path.
    }
  }
  if (!refresh) {
    const cached = await getSession();
    if (cached) return cached;
  }
  settings = settings || (await getSettings());
  if (!settings.accessKey) {
    throw new EdgeBrainError(
      "credentials",
      "Sign in, or set the Edge Brain access key in options",
    );
  }
  const fresh = await (await direct()).session(settings.accessKey);
  await putSession(fresh);
  return fresh;
}

/** Run an authed call; on 401 the session is re-minted once. */
async function authed(fn) {
  try {
    return await fn(await token());
  } catch (err) {
    // A credentials failure on a non-daemon route while the daemon is
    // configured usually means the probe blinked — force one re-resolve;
    // if the daemon is back, retry there (it injects its own key).
    if (err instanceof EdgeBrainError && err.kind === "credentials") {
      const s = await getSettings().catch(() => null);
      const route = await router.resolve().catch(() => null);
      if (s?.connectionDaemon !== false && route && route.route !== "daemon") {
        const next = await router.resolve(true).catch(() => null);
        if (next?.route === "daemon") return await fn(await token());
      }
    }
    if (
      err instanceof EdgeBrainError &&
      err.kind === "credentials" &&
      settings?.accessKey
    ) {
      await clearSession();
      return await fn(await token({ refresh: true }));
    }
    // Tag auth failures with the route that produced them — a 401 through
    // the daemon means the injected key was rejected; a 401 on direct
    // means the session/key is stale.
    if (err instanceof EdgeBrainError && err.kind === "credentials") {
      const route = await router.resolve().catch(() => null);
      if (route?.route) err.message += ` [route: ${route.route}]`;
    }
    throw err;
  }
}

async function status() {
  try {
    const s = settings || (await getSettings());
    const route = await router.resolve();
    const account = await getAccount();
    const authed_ = Boolean(
      account?.refreshToken || s.accessKey || s.timelineKey,
    );
    let profile;
    if (route.client) {
      try {
        profile = (await route.client.health()).profile;
      } catch {
        /* health is best-effort on the resolved route */
      }
    }
    return {
      ok: Boolean(route.client),
      connected: authed_,
      route: route.route,
      routeDetail: route.detail,
      profile,
      endpoint: s.endpoint,
      cloudEndpoint: s.cloudEndpoint,
      unread: (await getState("unread")) || 0,
      account: account
        ? { email: account.email, displayName: account.displayName }
        : null,
      signedIn: Boolean(account?.refreshToken),
    };
  } catch (err) {
    return { ok: false, connected: false, route: "offline", error: err.message };
  }
}

// --------------------------------------------------------------------------
// Digital activity sensing
// --------------------------------------------------------------------------

function domainList(text) {
  return (text || "")
    .split(/[\s,]+/)
    .map((d) => d.trim().toLowerCase())
    .filter(Boolean);
}

function rebuildTracker(s) {
  tracker = new ActivityTracker({
    device: s.deviceName || "chrome",
    allowlist: domainList(s.domainAllowlist),
    blocklist: domainList(s.domainBlocklist),
    recordTitles: s.senseTitles !== false && s.recordTitles !== false,
    recordDomain: s.senseDomains !== false,
    recordDuration: s.senseDuration !== false,
    recordUrl: s.senseDomains !== false,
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
  await setState("unread", ((await getState("unread")) || 0) + 1);
  await refreshBadge();
}

async function pollContext() {
  try {
    const cursor = await getState("thothNotifyCursor");
    if (Number.isInteger(cursor) && settings?.notifications !== false) {
      const batch = await authed((token) => client().thothEvents(token, cursor));
      for (const event of batch.events || []) {
        if (event.type === "notify" && event.data?.targets?.includes("browser")) {
          await notify(event.data.title || "Thoth", event.data.body || "", "thoth-notify-" + event.seq);
        }
        if (event.type === "proactive" && event.data?.target === "browser") {
          await notify("Thoth", "New finding on Edge Brain", "thoth-proactive-" + event.seq);
        }
        await setState("thothNotifyCursor", event.seq);
      }
    }
  } catch (_) {
    // Existing timeline/room notifications remain independent.
  }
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

// Non-web schemes can't host content scripts or a debugger session.
const UNREADABLE_RE =
  /^(chrome|chrome-extension|edge|brave|opera|vivaldi|about|view-source|devtools|file|data|javascript|blob):/;

async function pageExtract(tabId) {
  try {
    const [result] = await chrome.scripting.executeScript({
      target: { tabId },
      func: extractPageText,
    });
    return result?.result || null;
  } catch {
    return null; // restricted page (store, pdf viewer…) — title/URL only
  }
}

/**
 * Extraction merged with the tab record: title/URL still surface when
 * content can't be read (non-web scheme or total extract failure).
 */
async function pageContext(tab) {
  if (!tab) return null;
  const restricted = UNREADABLE_RE.test(tab.url || "");
  const extract = restricted ? null : await pageExtract(tab.id);
  return {
    title: tab.title,
    url: tab.url,
    restricted: restricted || !extract,
    ...(extract || {}),
  };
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
  if (page.text) parts.push(`Page content (excerpt):\n${page.text.slice(0, 6000)}`);
  return attachBlock("page", parts);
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
// Browser jobs — work the Edge Brain queues for THIS browser (no agent-side
// browser, no ssh). The extension claims a job, drives an inactive tab and
// reports the result back. The job's tab stays open so the user can see the
// page the agent fetched.
// --------------------------------------------------------------------------

async function pollBrowserJobs() {
  try {
    const { job } = await authed((tok) =>
      client().browserJobNext(tok, {
        wait: 0,
        device: settings?.deviceName || "chrome",
      }),
    );
    if (!job) return;
    const result = await runBrowserJob(job).catch((err) => ({
      ok: false,
      error: String(err?.message || err),
    }));
    await authed((tok) => client().browserJobResult(tok, job.id, result));
  } catch (err) {
    console.warn("thoth: browser job poll failed", err.message);
  }
}

async function runBrowserJob(job) {
  const tab = await chrome.tabs.create({ active: false });
  const step = async (fn, args) => {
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
  let text = "";
  let title = "";
  try {
    for (const s of job.ops || []) {
      switch (s.op) {
        case "goto":
          await chrome.tabs.update(tab.id, { url: s.url });
          await waitLoaded();
          break;
        case "wait":
          await new Promise((r) =>
            setTimeout(r, Math.min(s.ms || 1000, 15_000)));
          break;
        case "extract_text": {
          await waitLoaded();
          const out = await step(extractPageText, []);
          text = out?.url
            ? `${out.url}\n=====\n${out.text || ""}`
            : out?.text || "";
          title = out?.title || title;
          break;
        }
        default:
          break;
      }
    }
    const final = await chrome.tabs.get(tab.id);
    return { ok: true, url: final.url || "", title: final.title || title, text };
  } catch (err) {
    return { ok: false, error: String(err?.message || err), url: "", text };
  }
}

// --------------------------------------------------------------------------
// Browser automation executor (user-approved plans only)
// --------------------------------------------------------------------------

// Steps that can spend money, send messages or change shared state always need
// explicit authorization regardless of mode.
const SENSITIVE_OPS = new Set(["click", "type", "press"]);

async function tabGrants() {
  const { tabControl } = await chrome.storage.session.get("tabControl");
  return parseGrants(tabControl);
}

async function setTabControl(tabId, allow) {
  const grants = updateGrants(await tabGrants(), tabId, allow);
  await chrome.storage.session.set({ tabControl: [...grants] });
  return grants.has(tabId);
}

chrome.tabs.onRemoved.addListener((tabId) => setTabControl(tabId, false).catch(() => {}));

async function runAutomation(plan, { tabId, controlTabId } = {}) {
  const s = settings || (await getSettings());
  const mode = s.automationMode || "assist";
  const target = automationTarget({ mode, controlTabId, grants: await tabGrants() });

  // Assist: read + recommend only — never executes page actions.
  if (target.kind === "advisory") {
    return {
      ok: false,
      mode,
      error:
        "Assist mode never executes page actions — the plan above is advisory only",
      results: [{ op: "plan", description: describePlan(plan) }],
    };
  }

  // Autonomous: the work belongs to the Edge Brain's own browser environment,
  // not the user's active browser.
  if (target.kind === "delegate") {
    const prompt = `Browser automation workflow (autonomous):\n${describePlan(plan)}\n` +
      plan.steps
        .map((st) => `- ${st.op} ${st.url || st.selector || st.ms || ""}`)
        .join("\n");
    const result = await authed((tok) =>
      client().runLocalTask(tok, { prompt }),
    );
    return { ok: true, mode, delegated: true, result };
  }

  // Interactive: approved actions inside the user's browser.
  const results = [];
  // The workflow gets its own tab so it never hijacks what the user reads;
  // an agent loop reuses the same tab across rounds (tabId from the caller).
  let tab = null;
  const reuse = target.kind === "tab" ? target.tabId : tabId;
  if (reuse != null) {
    tab = await chrome.tabs.get(reuse).catch(() => null);
  }
  tab ??= await chrome.tabs.create({ active: false });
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
              s.selector ?? null,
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
            ...(await step(domPress, [s.selector ?? null, s.key])),
          });
          break;
        case "scroll":
          results.push({
            op: "scroll",
            ...(await step(domScroll, [s.selector ?? null, s.x ?? 0, s.y ?? 0])),
          });
          break;
        case "extract":
          results.push({
            op: "extract",
            value: await step(domExtract, [s.selector ?? null, s.attr ?? null]),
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
      ? (el[attr] ?? el.getAttribute(attr) ?? "")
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
  saveSettings: async ({ settings: patch }) => {
    settings = await saveSettings(patch || {});
    return settings;
  },
  health: async () => {
    settings = settings || (await getSettings());
    return client().health();
  },

  page: async () => {
    const tab = await activeTab();
    if (!tab) return null;
    return {
      tabId: tab.id,
      ...(await pageContext(tab)),
    };
  },

  chat: async ({
    text,
    withPage,
    withTabs,
    withMemory,
    model,
    context,
    fileIds,
    reasoningEffort,
  }) => {
    const s = settings || (await getSettings());
    let body = text;

    if (withTabs ?? s.attachTabs) {
      const tabs = await api.tabs();
      if (tabs.length) {
        body =
          attachBlock("open tabs", [
            `Open tabs: ${tabs
              .slice(0, 10)
              .map((t) => t.title || t.url)
              .join(" | ")}`,
          ]) + body;
      }
    }
    if (withMemory ?? s.attachMemory) {
      try {
        const mems = await authed((tok) =>
          client().memories(tok, { limit: 5 }),
        );
        if (Array.isArray(mems) && mems.length) {
          body =
            attachBlock("memories", [
              "Relevant memories:",
              ...mems
                .slice(0, 5)
                .map((m) => `- ${(m.content || "").slice(0, 300)}`),
            ]) + body;
        }
      } catch {
        /* memory attach is best-effort */
      }
    }
    if (withPage ?? s.autoAttachPage) {
      const tab = await activeTab();
      if (tab) body = pageContextBlock(await pageContext(tab)) + body;
    }
    body =
      attachBlock("browser tools", [
        "You can drive the user's browser. To act, end your reply with a",
        'fenced ```thoth-automation block: {"name":"…","steps":[…]} — one',
        "plan per reply; step results come back as an attachment, then you",
        "continue with the next plan or give the final answer.",
        "ops: goto{url} click{selector} type{selector,value} press{key}",
        "scroll{selector?} extract{selector?,attr?} wait{ms|selector} shot{}",
        "The Chrome Web Store blocks all scripting — on store pages only",
        "goto navigation works, so navigate for the user instead of clicking.",
      ]) + body;
    return authed((tok) =>
      client().sendMessage(tok, {
        text: body,
        context,
        fileIds,
        reasoningEffort,
        model: model !== "auto" ? model : undefined,
      }),
    );
  },

  // Codex browsing agent turn — raw completions passthrough with page context.
  browse: async ({ messages, withPage = true }) => {
    let msgs = messages;
    if (withPage) {
      const tab = await activeTab();
      const page = tab ? await pageContext(tab) : null;
      if (page) {
        msgs = [
          ...messages.slice(0, -1),
          {
            role: "user",
            content:
              pageContextBlock(page) +
              `Current tab: ${page.title || page.url}\nURL: ${page.url}\n\n` +
              (messages.at(-1)?.content || ""),
          },
        ];
      }
    }
    return authed((tok) => client().chatCompletions(tok, { messages: msgs }));
  },

  thothSelect: async ({ enabled }) => {
    if (enabled !== true) {
      await setState("thothNotifyCursor", null);
      return {};
    }
    const value = await authed((token) => client().json("v1/thoth/state", { token }));
    await setState("thothNotifyCursor", value.seq);
    return {};
  },
  thothSnapshot: async () => authed(async (token) => {
    const value = await client().json("v1/thoth/state", { token });
    return { seq: value.seq, turns: value.turns, presence: value.presence,
      source: settings?.browserDeviceId ? "browser:" + settings.browserDeviceId.slice(0,80) : "browser" };
  }),
  thothEvents: async ({ after }) => authed((token) => client().thothEvents(token, after)),
  thothSend: async ({ text, turnId, withPage }) => {
    let context;
    if (withPage) {
      const tab = await activeTab();
      if (!tab || tab.incognito || isRestrictedUrl(tab.url)) throw Error("Page unavailable");
      const page = await pageContext(tab);
      context = { title: page?.title || "", excerpt: (page?.text || "").slice(0, 5000) };
    }
    return authed((token) => client().thoth(token, text, turnId, context,
      settings?.browserDeviceId ? "browser:" + settings.browserDeviceId.slice(0,80) : "browser"));
  },
  thothStop: async ({ turnId }) => authed((token) => client().json("v1/thoth/interrupt", {
    token, method: "POST", body: { turn_id: turnId },
  })),
  thothShare: async ({ tabId, id, url }) => {
    const tab = await activeTab();
    if (!tab || tab.incognito || tab.id !== tabId || tab.url !== url || isRestrictedUrl(tab.url))
      throw Error("Page changed. Review the selected page again.");
    const page = await pageContext(tab);
    if (!page?.text || page.url !== url) throw Error("No shareable page text");
    return authed((token) => client().shareForResearch(token,
      [page.title, page.text].join("\n").slice(0, 4000), id));
  },

  history: async () => authed((tok) => client().messages(tok, { limit: 30 })),

  timeline: async ({ minutes }) =>
    authed((tok) => client().timeline(tok, { minutes })),

  memories: async ({ limit }) =>
    authed((tok) => client().memories(tok, { limit })),

  saveMemory: async ({ scope }) => {
    const tab = await activeTab();
    const page = tab ? await pageContext(tab) : null;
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
    const page = tab ? await pageContext(tab) : null;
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
    const tabs = await chrome.tabs.query({});
    // Incognito stays invisible to the companion — the extension never
    // requests incognito access and excludes its tabs here too.
    return tabs
      .filter((t) => !t.incognito && /^https?:/.test(t.url || ""))
      .map((t) => ({ id: t.id, title: t.title, url: t.url, active: t.active }));
  },

  crossTab: async ({ prompt }) => {
    const tabs = await api.tabs();
    const extracts = [];
    for (const t of tabs.slice(0, 8)) {
      if (t.incognito || isRestrictedUrl(t.url)) continue;
      const page = await pageContext(t);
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
    const page = tab ? await pageContext(tab) : null;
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
  markRead: async () => {
    await setState("unread", 0);
    await refreshBadge();
    return { ok: true };
  },
  automation: async ({ plan, tabId, controlTabId }) => runAutomation(plan, { tabId, controlTabId }),
  tabControl: async ({ tabId, allow }) => ({ allowed: await setTabControl(tabId, !!allow) }),
  tabControlState: async ({ tabId }) => ({ allowed: (await tabGrants()).has(tabId) }),
  flush: () => flushSpool(),

  // --- account + connectivity --------------------------------------------

  signIn: async () => {
    const s = await getSettings();
    const account = await signIn(s.cloudEndpoint);
    await registerBrowserDevice(s, account);
    router.invalidate();
    await refreshBadge();
    return account;
  },

  signOut: async () => {
    await signOut();
    await clearSession();
    router.invalidate();
    await refreshBadge();
    return { ok: true };
  },

  account: () => getAccount(),

  connStatus: async () => {
    const r = await router.resolve();
    const account = await getAccount();
    return {
      route: r.route,
      detail: r.detail,
      signedIn: Boolean(account?.refreshToken),
      email: account?.email || null,
    };
  },

  // Edge Brains + nodes the signed-in user can reach through the cloud.
  listBrains: async () => {
    const s = await getSettings();
    const cloud = createCloudClient(s.cloudEndpoint);
    const tok = await getIdToken();
    const { devices = [] } = await cloud.listDevices(tok, {
      includeOffline: true,
    });
    return devices.map((d) => ({
      id: d.device_uuid || d.device_id,
      name: d.device_name || d.device_uuid,
      type: d.device_type,
      online: Boolean(d.online),
      lastSeen: d.last_seen || d.updated_at || null,
    }));
  },

  selectBrain: async ({ deviceId, name }) => {
    settings = await saveSettings({ brainDeviceId: deviceId });
    if (name) await setState("brainName", name);
    router.invalidate();
    return { ok: true };
  },

  registerDevice: async () => {
    const s = await getSettings();
    const account = await getAccount();
    return registerBrowserDevice(s, account);
  },

  revokeDevice: async () => {
    const s = await getSettings();
    if (!s.browserDeviceId) return { ok: true };
    const cloud = createCloudClient(s.cloudEndpoint);
    const tok = await getIdToken();
    await cloud.deleteDevice(tok, s.browserDeviceId);
    settings = await saveSettings({ browserDeviceId: "" });
    return { ok: true };
  },

  settingsSaved: async () => {
    settings = await getSettings();
    rebuildTracker(settings);
    router.invalidate();
    await clearSession();
    await refreshBadge();
    return { ok: true };
  },
};

// Register this browser once per install as a "browser" sensing device in the
// shared cloud registry — the same registry desktop/mobile devices use.
async function registerBrowserDevice(s, account) {
  if (!account?.refreshToken) return null;
  const cloud = createCloudClient(s.cloudEndpoint);
  const tok = await getIdToken();
  const deviceId =
    s.browserDeviceId || `browser-${crypto.randomUUID().slice(0, 12)}`;
  await cloud.registerDevice(tok, {
    device_id: deviceId,
    device_name: s.deviceName || "Chrome",
    device_type: "browser",
    hardware_info: {
      platform: "chrome-extension",
      ua: navigator.userAgent.slice(0, 200),
    },
  });
  if (!s.browserDeviceId)
    settings = await saveSettings({ browserDeviceId: deviceId });
  return { deviceId };
}

// Toolbar badge = live route + unread-notification count.
async function refreshBadge() {
  try {
    const r = await router.resolve();
    const unread = (await getState("unread")) || 0;
    const map = {
      daemon: ["DAE", "#22c55e"],
      direct: ["LAN", "#22c55e"],
      relay: ["CLD", "#0ea5e9"],
      offline: ["OFF", "#f59e0b"],
    };
    const [text, color] = map[r.route] || ["?", "#ef4444"];
    await chrome.action.setBadgeText({
      text: unread > 0 ? `${text}${unread > 9 ? "+" : unread}` : text,
    });
    await chrome.action.setBadgeBackgroundColor({ color });
  } catch {
    await chrome.action.setBadgeText({ text: "" }).catch(() => {});
  }
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (String(message?.type).startsWith("thoth") &&
      _sender.url !== chrome.runtime.getURL("src/sidepanel/panel.html")) return false;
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
  ["thoth", "Thothcraft", ["all"]],
  ["thoth-ask", "Ask about selected text", ["selection"], "thoth"],
  ["thoth-explain", "Explain selected text", ["selection"], "thoth"],
  ["thoth-memory", "Save to memory", ["selection", "page"], "thoth"],
  ["thoth-note", "Create a note", ["selection", "page"], "thoth"],
  ["thoth-delegate", "Delegate as task", ["selection"], "thoth"],
  ["thoth-summarize", "Summarize webpage", ["page"], "thoth"],
  ["thoth-kb", "Send file to Edge Brain", ["page", "link"], "thoth"],
  ["thoth-watch", "Monitor webpage for changes", ["page"], "thoth"],
];

chrome.runtime.onInstalled.addListener(async () => {
  chrome.contextMenus.removeAll();
  for (const [id, title, contexts, parentId] of MENUS) {
    chrome.contextMenus.create({ id, title, contexts, parentId });
  }
  await chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });
  chrome.idle.setDetectionInterval(IDLE_SECONDS);
  chrome.alarms.create(FLUSH_ALARM, { periodInMinutes: 1 });
  chrome.alarms.create(POLL_ALARM, { periodInMinutes: 5 });
  chrome.alarms.create(BROWSER_JOBS_ALARM, { periodInMinutes: 0.5 });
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
        .sendMessage({
          type: "panel:ask",
          selection: info.selectionText || "",
          intent: "ask",
        })
        .catch(() => {});
      break;
    case "thoth-explain":
      chrome.runtime
        .sendMessage({
          type: "panel:ask",
          selection: info.selectionText || "",
          intent: "explain",
        })
        .catch(() => {});
      break;
    case "thoth-memory":
      api
        .saveMemory({ scope: info.selectionText ? "selection" : "page" })
        .catch(console.warn);
      break;
    case "thoth-note":
      chrome.runtime
        .sendMessage({
          type: "panel:note",
          selection: info.selectionText || "",
        })
        .catch(() => {});
      break;
    case "thoth-delegate":
      chrome.runtime
        .sendMessage({
          type: "panel:delegate",
          selection: info.selectionText || "",
        })
        .catch(() => {});
      break;
    case "thoth-summarize":
      chrome.runtime
        .sendMessage({ type: "panel:ask", intent: "summarize" })
        .catch(() => {});
      break;
    case "thoth-kb":
      api
        .sendDocument()
        .then(() => notify("Knowledge base", "Page sent to Edge Brain"))
        .catch(console.warn);
      break;
    case "thoth-watch":
      chrome.runtime
        .sendMessage({ type: "panel:watch", url: info.pageUrl || "" })
        .catch(() => {});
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
  else if (alarm.name === BROWSER_JOBS_ALARM) await pollBrowserJobs();
});

// Top-level init — does not rely on onInstalled firing (alarms.create with an
// existing name just replaces; context menus are install-scoped so they stay
// there). Covers missed install events and every service-worker wake.
chrome.idle.setDetectionInterval(IDLE_SECONDS);
chrome.alarms.create(FLUSH_ALARM, { periodInMinutes: 1 });
chrome.alarms.create(POLL_ALARM, { periodInMinutes: 5 });
chrome.alarms.create(BROWSER_JOBS_ALARM, { periodInMinutes: 0.5 });
pollBrowserJobs();
getSettings().then(async (s) => {
  settings = s;
  if (!tracker) rebuildTracker(s);
  await refreshBadge();
});
