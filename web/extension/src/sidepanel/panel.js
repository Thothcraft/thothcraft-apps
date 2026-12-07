/**
 * Thothcraft sidebar — all Edge Brain calls go through the service worker.
 */

import { extractAutomation, describePlan } from "../lib/automation.js";
import { categorizeDomain, categoryLabel, hostOf } from "../lib/categorize.js";

const $ = (id) => document.getElementById(id);
const els = {
  conn: $("conn"),
  connDot: $("conn-dot"),
  connLabel: $("conn-label"),
  favicon: $("page-favicon"),
  pageTitle: $("page-title"),
  pageDomain: $("page-domain"),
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
  analytics: $("analytics"),
  timeline: $("timeline"),
  tabs: $("tabs"),
  devices: $("devices"),
  messages: $("messages"),
  input: $("input"),
  send: $("send"),
  mic: $("mic"),
};

let currentPage = null;
let pendingAutomation = null;
let sending = false;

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

// --------------------------------------------------------------------------
// Header / connection
// --------------------------------------------------------------------------

async function refreshStatus() {
  const { data } = await call("status");
  const connected = data?.connected && data?.ok;
  els.conn.className = `conn ${connected ? "ok" : "bad"}`;
  els.connLabel.textContent = connected
    ? "Edge Brain connected"
    : "Edge Brain offline";
}

els.conn.addEventListener("click", () => chrome.runtime.openOptionsPage());

// --------------------------------------------------------------------------
// Page card + context
// --------------------------------------------------------------------------

async function refreshPage() {
  const { data } = await call("page");
  if (!data) return;
  currentPage = data;
  els.pageTitle.textContent = data.title || data.url || "—";
  const host = hostOf(data.url || "");
  els.pageDomain.textContent = host || "—";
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

// --------------------------------------------------------------------------
// Rooms & devices
// --------------------------------------------------------------------------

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
  els.devices.innerHTML = rooms.length
    ? rooms
        .map((r) => {
          const doc = r.room || {};
          const occupied = isOccupied(doc);
          const devices = (doc.devices || [])
            .map((d) => esc(d.device_name || d.device_id || "device"))
            .join(", ");
          return (
            `<li>${esc(doc.name || r.device_name || "Room")} — ` +
            `<b>${occupied ? "occupied" : "empty"}</b>` +
            (devices ? ` · <span class="muted">${devices}</span>` : "") +
            `</li>`
          );
        })
        .join("")
    : '<li class="muted">No rooms registered</li>';
}

// --------------------------------------------------------------------------
// Timeline + analytics
// --------------------------------------------------------------------------

async function refreshTimeline() {
  const [{ data: tl }, { data: analytics }] = await Promise.all([
    call("timeline", { minutes: 60 }),
    call("analytics", { days: 1 }),
  ]);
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
  for (const minute of tl.minutes.slice(0, 60)) {
    const stamp = minute.minute.slice(11, 16);
    for (const obs of (minute.observations || []).slice(0, 3)) {
      rows.push(
        `<li><span class="stamp">${stamp}</span>` +
          `<span class="kind">${esc(obs.kind)}</span>` +
          `<span class="label" title="${esc(obs.device)}">${esc(obs.label)}</span></li>`,
      );
    }
    const report = reports.get(minute.minute.slice(0, 16));
    if (report) {
      rows.push(
        `<li><span class="stamp">${stamp}</span><span class="kind">report</span>` +
          `<span class="label report">${esc(report)}</span></li>`,
      );
    }
  }
  els.timeline.innerHTML =
    rows.join("") ||
    '<li><span class="label muted">No observations yet — browse a little.</span></li>';
}

// --------------------------------------------------------------------------
// Tabs
// --------------------------------------------------------------------------

async function refreshTabs() {
  const { data } = await call("tabs");
  const tabs = data || [];
  els.tabs.innerHTML = tabs
    .map(
      (t) =>
        `<li class="${t.active ? "active" : ""}" title="${esc(t.url)}">${esc(t.title || t.url)}</li>`,
    )
    .join("");
}

$("tabs-compare").addEventListener("click", async () => {
  msg("u", "Compare and summarize my open tabs");
  const pending = msg("a", "Reading tabs…", { pending: true });
  const { ok, data, error } = await call("crossTab", {
    prompt: "Compare and summarize the open tabs. What connects them?",
  });
  pending.remove();
  if (ok) reply(data.text);
  else msg("sys", error || "Tab comparison failed");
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
  const { ok, data, error } = await call("chat", { text: text.trim() });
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
    msg(m.sender === "human" ? "u" : "a", m.text);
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
  const { ok, data, error } = await call("delegate", { prompt, scope: "page" });
  els.delegateResult.textContent = ok ? data.content : `Failed: ${error}`;
});

// --------------------------------------------------------------------------
// Automation approval card
// --------------------------------------------------------------------------

function showAutomation(plan) {
  pendingAutomation = plan;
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

// Speak assistant replies when voice is enabled — triggered by double-click.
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
// Cross-window requests (context menus)
// --------------------------------------------------------------------------

chrome.runtime.onMessage.addListener((message) => {
  if (message?.type === "panel:ask" && message.selection) {
    els.input.value = `About this selection: "${message.selection.slice(0, 500)}" — `;
    els.input.focus();
  } else if (message?.type === "panel:delegate") {
    els.delegateBox.hidden = false;
    els.delegatePrompt.focus();
  }
});

// --------------------------------------------------------------------------
// Boot + refresh loop
// --------------------------------------------------------------------------

refreshStatus();
refreshPage();
refreshRooms();
refreshTimeline();
refreshTabs();
loadHistory();
setInterval(refreshStatus, 15_000);
setInterval(refreshPage, 3_000);
setInterval(refreshTimeline, 60_000);
