/**
 * Thothcraft sidebar — Chat / Timeline / Memory / Tasks.
 * All Brain calls go through the service worker; the worker picks the route
 * (daemon → direct → relay) — the panel only renders.
 */

import { extractAutomation, describePlan } from "../lib/automation.js";
import { categorizeDomain, categoryLabel, hostOf } from "../lib/categorize.js";
import {
  stripControlMarkers,
  stripAttachments,
} from "../lib/edge-client.js";

const $ = (id) => document.getElementById(id);
const els = {
  connDot: $("conn-dot"),
  brainName: $("brain-name"),
  brainPicker: $("brain-picker"),
  routeLabel: $("route-label"),
  settingsBtn: $("settings-btn"),
  ctxToggle: $("ctx-toggle"),
  ctxBody: $("ctx-body"),
  ctxAge: $("ctx-age"),
  favicon: $("page-favicon"),
  pageTitle: $("page-title"),
  context: $("context"),
  room: $("room"),
  roomDot: $("room-dot"),
  roomLabel: $("room-label"),
  delegateBox: $("delegate-box"),
  delegatePrompt: $("delegate-prompt"),
  delegateResult: $("delegate-result"),
  automationBox: $("automation-box"),
  automationName: $("automation-name"),
  automationSteps: $("automation-steps"),
  automationResult: $("automation-result"),
  tlDate: $("tl-date"),
  analytics: $("analytics"),
  timeline: $("timeline"),
  memSearch: $("mem-search"),
  memories: $("memories"),
  tasksAutoBox: $("tasks-auto-box"),
  tasksAutoName: $("tasks-auto-name"),
  taskList: $("task-list"),
  messages: $("messages"),
  input: $("input"),
  send: $("send"),
  mic: $("mic"),
  model: $("model"),
  attPage: $("att-page"),
  attTabs: $("att-tabs"),
  attMemory: $("att-memory"),
  composer: $("composer"),
};

let currentPage = null;
let pendingAutomation = null;
let sending = false;
let timelineKind = "";
let taskLog = [];

const call = (type, payload = {}) =>
  new Promise((resolve) => {
    chrome.runtime.sendMessage({ type, ...payload }, (reply) => {
      if (chrome.runtime.lastError)
        resolve({ ok: false, error: chrome.runtime.lastError.message });
      else resolve(reply || { ok: false, error: "no response" });
    });
  });

function esc(text) {
  const el = document.createElement("span");
  el.textContent = text ?? "";
  return el.innerHTML;
}

function msg(role, text, { pending = false } = {}) {
  const li = document.createElement("li");
  li.className = `${role}${pending ? " pending" : ""}`;
  li.innerHTML = render(text);
  els.messages.appendChild(li);
  li.scrollIntoView({ block: "nearest" });
  return li;
}

// Minimal safe markdown: escape first, then links/bold/code.
function render(text) {
  let html = esc(text || "");
  html = html
    .replace(/`([^`]+)`/g, "<code>$1</code>")
    .replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>")
    .replace(
      /(https?:\/\/[^\s<]+)/g,
      '<a href="$1" target="_blank" rel="noopener">$1</a>',
    )
    .replace(/\n/g, "<br>");
  return html;
}

function ago(stamp) {
  const s = Math.max(0, Math.round((Date.now() - stamp) / 1000));
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} minutes ago`;
  return `${Math.floor(s / 3600)} hours ago`;
}

// --------------------------------------------------------------------------
// Tabs
// --------------------------------------------------------------------------

for (const tab of document.querySelectorAll(".tab")) {
  tab.addEventListener("click", () => {
    document
      .querySelectorAll(".tab")
      .forEach((t) => t.classList.toggle("active", t === tab));
    document
      .querySelectorAll(".view")
      .forEach((v) =>
        v.classList.toggle("active", v.id === `view-${tab.dataset.tab}`),
      );
    els.composer.hidden = tab.dataset.tab !== "chat";
    if (tab.dataset.tab === "timeline") refreshTimeline();
    if (tab.dataset.tab === "memory") refreshMemories();
    if (tab.dataset.tab === "tasks") refreshTasks();
  });
}

// --------------------------------------------------------------------------
// Header — connection + brain picker
// --------------------------------------------------------------------------

const ROUTE_LABEL = {
  daemon: "Desktop",
  direct: "Local",
  relay: "Cloud",
  offline: "Offline",
};

async function refreshStatus() {
  const { data } = await call("status");
  const live = data?.route && data.route !== "offline";
  els.connDot.className = `dot ${live ? "ok" : "bad"}`;
  els.routeLabel.textContent = ROUTE_LABEL[data?.route] || "—";
  els.brainName.textContent = data?.signedIn
    ? data.account?.displayName?.split(" ")[0] || "Edge Brain"
    : "Edge Brain";
  call("markRead");
}

els.settingsBtn.addEventListener("click", () => chrome.runtime.openOptionsPage());

els.brainPicker.addEventListener("click", async () => {
  // Signed-in users pick among registered devices; everyone else goes to
  // settings for the manual endpoint.
  const { data, ok } = await call("listBrains");
  if (!ok || !data?.length) {
    chrome.runtime.openOptionsPage();
    return;
  }
  const names = data
    .map((d, i) => `${i + 1}. ${d.name} (${d.type || "device"})${d.online ? "" : " — offline"}`)
    .join("\n");
  const pick = prompt(`Choose an Edge Brain:\n\n${names}`);
  const index = Number.parseInt(pick || "", 10) - 1;
  if (data[index]) {
    await call("selectBrain", { deviceId: data[index].id, name: data[index].name });
    refreshStatus();
  }
});

// --------------------------------------------------------------------------
// Context card (collapsible)
// --------------------------------------------------------------------------

let ctxCollapsed = false;
let ctxUpdatedAt = Date.now();
els.ctxToggle.addEventListener("click", () => {
  ctxCollapsed = !ctxCollapsed;
  els.ctxBody.hidden = ctxCollapsed;
  els.ctxToggle.textContent = ctxCollapsed ? "▸" : "▾";
});

async function refreshPage() {
  const { data } = await call("page");
  if (!data) return;
  currentPage = data;
  ctxUpdatedAt = Date.now();
  els.pageTitle.textContent = data.title || data.url || "—";
  const host = hostOf(data.url || "");
  if (host) {
    const favicon = new URL(chrome.runtime.getURL("_favicon/"));
    favicon.searchParams.set("pageUrl", data.url);
    favicon.searchParams.set("size", "16");
    els.favicon.src = favicon.href;
    els.favicon.hidden = false;
  }
  const cat = categorizeDomain(host);
  els.context.textContent = host ? `${categoryLabel(cat)} — ${host}` : "Idle";
}

setInterval(() => {
  els.ctxAge.textContent = ago(ctxUpdatedAt);
}, 15_000);

async function refreshRooms() {
  const { ok, data } = await call("rooms");
  if (!ok) return;
  const rooms = data?.rooms || [];
  const isOccupied = (doc) => {
    const v = doc.occupancy ?? doc.occupied;
    return v === true || v === "occupied" || (typeof v === "number" && v > 0.5);
  };
  const first = rooms[0];
  if (first) {
    const doc = first.room || {};
    const occupied = isOccupied(doc);
    els.room.hidden = false;
    els.roomDot.className = `room-dot${occupied ? " on" : ""}`;
    els.roomLabel.textContent = `${doc.name || first.device_name || "Room 1"} · ${occupied ? "Occupied" : "Empty"}`;
  }
}

// --------------------------------------------------------------------------
// Timeline tab — the unified Edge Brain timeline, not a local copy
// --------------------------------------------------------------------------

for (const chip of document.querySelectorAll("#view-timeline .chip-btn")) {
  chip.addEventListener("click", () => {
    document
      .querySelectorAll("#view-timeline .chip-btn")
      .forEach((c) => c.classList.toggle("active", c === chip));
    timelineKind = chip.dataset.kind;
    refreshTimeline();
  });
}

async function refreshTimeline() {
  const [{ data: tl }, { data: analytics }] = await Promise.all([
    call("timeline", { minutes: 60 }),
    call("analytics", { days: 1 }),
  ]);
  els.tlDate.textContent = new Date().toLocaleDateString(undefined, {
    month: "long",
    day: "numeric",
  });
  // Analytics chips — today's seconds per category.
  const today = Object.values(analytics || {})[0] || {};
  const chips = Object.entries(today)
    .filter(([, s]) => s >= 60)
    .sort((a, b) => b[1] - a[1])
    .map(
      ([cat, s]) =>
        `<span class="chip">${esc(categoryLabel(cat))} <b>${Math.round(s / 60)}m</b></span>`,
    );
  els.analytics.innerHTML = chips.join("");

  if (!tl?.minutes) return;
  const rows = [];
  const reports = new Map();
  for (const r of tl.reports || []) {
    if (r.summary) reports.set(r.start.slice(0, 16), r.summary);
  }
  for (const minute of tl.minutes.slice(0, 120)) {
    const stamp = minute.minute.slice(11, 16);
    for (const obs of (minute.observations || []).slice(0, 3)) {
      if (timelineKind && obs.kind !== timelineKind) continue;
      rows.push(
        `<li><span class="stamp">${stamp}</span>` +
          `<span class="kind">${esc(obs.kind)}</span>` +
          `<span class="label" title="${esc(obs.device)}">${esc(obs.label)}</span></li>`,
      );
    }
    const report = reports.get(minute.minute.slice(0, 16));
    if (report && (!timelineKind || timelineKind === "")) {
      rows.push(
        `<li class="ctx"><span class="stamp">${stamp}</span>` +
          `<span class="label report"><b>CONTEXT</b> ${esc(report)}</span></li>`,
      );
    }
  }
  els.timeline.innerHTML =
    rows.join("") ||
    '<li><span class="label muted">No observations yet — browse a little.</span></li>';
}

// --------------------------------------------------------------------------
// Memory tab — saved webpages/documents + semantic search
// --------------------------------------------------------------------------

async function refreshMemories(query) {
  const limit = query ? 50 : 25;
  const { ok, data } = await call("memories", { limit });
  if (!ok || !Array.isArray(data)) return;
  const q = (query || "").toLowerCase();
  const items = q
    ? data.filter(
        (m) =>
          (m.content || "").toLowerCase().includes(q) ||
          (m.title || "").toLowerCase().includes(q),
      )
    : data;
  els.memories.innerHTML = items.length
    ? items
        .slice(0, 30)
        .map((m) => {
          const meta = m.metadata || {};
          const url = meta.url || "";
          const host = url ? hostOf(url) : "";
          const snippet = (m.content || "").replace(/\s+/g, " ").slice(0, 140);
          return (
            `<li class="mem">` +
            `<p class="mem-title">${esc(meta.title || m.title || m.category || "memory")}</p>` +
            (host ? `<p class="mem-url">${esc(host)}</p>` : "") +
            `<p class="mem-snippet">${esc(snippet)}</p>` +
            `</li>`
          );
        })
        .join("")
    : '<li class="muted">No memories saved yet — use “Save page” or right-click.</li>';
}

let memTimer;
els.memSearch.addEventListener("input", () => {
  clearTimeout(memTimer);
  memTimer = setTimeout(() => refreshMemories(els.memSearch.value), 350);
});
$("mem-save").addEventListener("click", async () => {
  const { ok, error } = await call("saveMemory", { scope: "page" });
  msg("sys", ok ? "Saved to Thoth memory." : error || "Save failed");
  refreshMemories();
});

// --------------------------------------------------------------------------
// Tasks tab — mode selector + pending approvals + recent activity
// --------------------------------------------------------------------------

async function refreshTasks() {
  const { data: s } = await call("settings");
  for (const c of document.querySelectorAll("#mode-chips .chip-btn")) {
    c.classList.toggle("active", c.dataset.mode === (s?.automationMode || "assist"));
  }
  els.taskList.innerHTML = taskLog
    .slice(-20)
    .reverse()
    .map(
      (t) =>
        `<li class="task ${t.state}">` +
        `<span class="stamp">${new Date(t.at).toTimeString().slice(0, 5)}</span>` +
        `<span class="t-label">${esc(t.label)}</span>` +
        `<span class="t-state">${t.state}</span></li>`,
    )
    .join("");
  $("tasks-empty").hidden = taskLog.length > 0;
}

for (const c of document.querySelectorAll("#mode-chips .chip-btn")) {
  c.addEventListener("click", async () => {
    const { data: s } = await call("settings");
    await call("saveSettings", { ...s, automationMode: c.dataset.mode });
    await call("settingsSaved");
    refreshTasks();
  });
}

function logTask(label, state) {
  taskLog.push({ label, state, at: Date.now() });
  refreshTasks();
}

$("tasks-auto-run").addEventListener("click", async () => {
  if (!pendingAutomation) return;
  els.tasksAutoBox.hidden = true;
  logTask(`Automation: ${pendingAutomation.name}`, "running");
  const { ok, data, error } = await call("automation", { plan: pendingAutomation });
  logTask(
    `Automation: ${pendingAutomation.name}`,
    ok && !data?.error ? "done" : "failed",
  );
  if (!ok) msg("sys", `Automation failed: ${error || data?.error}`);
  pendingAutomation = null;
});
$("tasks-auto-dismiss").addEventListener("click", () => {
  els.tasksAutoBox.hidden = true;
  pendingAutomation = null;
});

// --------------------------------------------------------------------------
// Chat
// --------------------------------------------------------------------------

async function send(text) {
  if (sending || !text.trim()) return;
  sending = true;
  els.send.disabled = true;
  msg("u", text);
  const pending = msg("a", "Thinking…", { pending: true });
  const { ok, data, error } = await call("chat", {
    text: text.trim(),
    withPage: els.attPage.checked,
    withTabs: els.attTabs.checked,
    withMemory: els.attMemory.checked,
    model: els.model.value,
  });
  pending.remove();
  sending = false;
  els.send.disabled = false;
  if (ok) reply(data.text);
  else msg("sys", error || "Edge Brain is unavailable");
}

function reply(text) {
  msg("a", text || "(empty reply)");
  const plan = extractAutomation(text);
  if (plan?.ok) showAutomation(plan.plan);
}

async function loadHistory() {
  const { ok, data } = await call("history");
  if (!ok || !Array.isArray(data)) return;
  for (const m of data.slice(-20)) {
    msg(
      m.sender === "human" ? "u" : "a",
      m.sender === "human"
        ? stripAttachments(m.text)
        : stripControlMarkers(m.text),
    );
  }
}

els.send.addEventListener("click", () => {
  send(els.input.value);
  els.input.value = "";
});
els.input.addEventListener("keydown", (e) => {
  if (e.key === "Enter") {
    send(els.input.value);
    els.input.value = "";
  }
});

// --------------------------------------------------------------------------
// Quick actions
// --------------------------------------------------------------------------

$("act-summarize").addEventListener("click", () =>
  send("Summarize the current webpage concisely."),
);
$("act-memory").addEventListener("click", async () => {
  msg("sys", "Saving to memory…");
  const { ok, error } = await call("saveMemory", { scope: "page" });
  msg("sys", ok ? "Saved to Thoth memory." : error || "Save failed");
});
$("act-delegate").addEventListener("click", () => {
  els.delegateBox.hidden = !els.delegateBox.hidden;
  els.delegatePrompt.focus();
});
$("delegate-cancel").addEventListener("click", () => {
  els.delegateBox.hidden = true;
});
$("delegate-run").addEventListener("click", async () => {
  const prompt = els.delegatePrompt.value.trim();
  if (!prompt) return;
  els.delegateResult.hidden = false;
  els.delegateResult.textContent = "Running on Edge Brain…";
  logTask(`Task: ${prompt.slice(0, 60)}`, "running");
  const { ok, data, error } = await call("delegate", { prompt, scope: "page" });
  els.delegateResult.textContent = ok ? data.content : `Failed: ${error}`;
  logTask(`Task: ${prompt.slice(0, 60)}`, ok ? "done" : "failed");
});

// --------------------------------------------------------------------------
// Automation approval card
// --------------------------------------------------------------------------

function showAutomation(plan) {
  pendingAutomation = plan;
  // Mirror into the Tasks tab approval queue.
  els.tasksAutoName.textContent = `${plan.name} — ${describePlan(plan).length} steps`;
  els.tasksAutoBox.hidden = false;
  els.automationBox.hidden = false;
  els.automationResult.hidden = true;
  els.automationName.textContent = plan.name;
  els.automationSteps.innerHTML = describePlan(plan)
    .map((s) => `<li>${esc(s)}</li>`)
    .join("");
}

$("automation-dismiss").addEventListener("click", () => {
  els.automationBox.hidden = true;
  pendingAutomation = null;
});
$("automation-run").addEventListener("click", async () => {
  if (!pendingAutomation) return;
  els.automationResult.hidden = false;
  els.automationResult.textContent = "Running…";
  logTask(`Automation: ${pendingAutomation.name}`, "running");
  const { ok, data, error } = await call("automation", {
    plan: pendingAutomation,
  });
  els.automationResult.textContent = ok
    ? data.results
        .map((r) =>
          r.error
            ? `✗ ${r.op}: ${r.error}`
            : `✓ ${r.op}${r.value ? ` → ${String(r.value).slice(0, 80)}` : ""}`,
        )
        .join("\n")
    : `Failed: ${error || data?.error}`;
  logTask(`Automation: ${pendingAutomation.name}`, ok ? "done" : "failed");
});

// --------------------------------------------------------------------------
// Voice
// --------------------------------------------------------------------------

let recorder = null;
els.mic.addEventListener("click", async () => {
  if (recorder?.state === "recording") {
    recorder.stop();
    return;
  }
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    recorder = new MediaRecorder(stream);
    const chunks = [];
    recorder.ondataavailable = (e) => chunks.push(e.data);
    recorder.onstop = async () => {
      els.mic.classList.remove("live");
      stream.getTracks().forEach((t) => t.stop());
      const buf = await new Blob(chunks, { type: "audio/webm" }).arrayBuffer();
      msg("sys", "Transcribing…");
      const { ok, data, error } = await call("transcribe", {
        audio: Array.from(new Uint8Array(buf)),
      });
      if (ok && data) els.input.value = data;
      else msg("sys", error || "Transcription unavailable");
    };
    recorder.start();
    els.mic.classList.add("live");
  } catch {
    msg("sys", "Microphone unavailable");
  }
});

// Speak assistant replies when voice is enabled — double-click a reply.
els.messages.addEventListener("dblclick", async (e) => {
  const li = e.target.closest("li.a");
  if (!li) return;
  const { ok, data } = await call("speak", {
    text: li.textContent.slice(0, 1500),
  });
  if (ok && data?.wav) {
    const blob = new Blob([new Uint8Array(data.wav)], { type: "audio/wav" });
    new Audio(URL.createObjectURL(blob)).play();
  }
});

// --------------------------------------------------------------------------
// Cross-window requests (context menus, popup)
// --------------------------------------------------------------------------

chrome.runtime.onMessage.addListener((message) => {
  if (message?.type === "panel:ask") {
    const intent = message.intent;
    if (intent === "summarize") {
      send("Summarize the current webpage concisely.");
    } else if (intent === "explain" && message.selection) {
      send(`Explain this in context: "${message.selection.slice(0, 500)}"`);
    } else if (message.selection) {
      els.input.value = `About this selection: "${message.selection.slice(0, 500)}" — `;
      els.input.focus();
    } else {
      els.input.focus();
    }
  } else if (message?.type === "panel:delegate") {
    els.delegateBox.hidden = false;
    if (message.selection)
      els.delegatePrompt.value = `Using this selection: "${message.selection.slice(0, 300)}" — `;
    els.delegatePrompt.focus();
  } else if (message?.type === "panel:note") {
    els.memSearch.value = message.selection || "";
    document.querySelector('[data-tab="memory"]').click();
  } else if (message?.type === "panel:watch") {
    send(
      `Watch this page for changes and brief me when it updates: ${message.url || "this page"}`,
    );
  }
});

// --------------------------------------------------------------------------
// Boot + refresh loop
// --------------------------------------------------------------------------

refreshStatus();
refreshPage();
refreshRooms();
refreshTimeline();
refreshTasks();
loadHistory();
setInterval(refreshStatus, 15_000);
setInterval(refreshPage, 3_000);
setInterval(refreshTimeline, 60_000);
