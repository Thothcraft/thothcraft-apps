/**
 * Thoth side panel — contextual conversation about the current page plus
 * explicit, per-tab browser control. Timeline and task management live in the
 * main Thoth apps; this surface deliberately does not duplicate them.
 * All Brain calls go through the service worker.
 */

import { extractAutomation, describePlan } from "../lib/automation.js";
import { hostOf } from "../lib/categorize.js";
import {
  stripControlMarkers,
  stripAttachments,
  attachBlock,
} from "../lib/edge-client.js";

const $ = (id) => document.getElementById(id);
const els = {
  connDot: $("conn-dot"),
  settingsBtn: $("settings-btn"),
  favicon: $("page-favicon"),
  pageTitle: $("page-title"),
  tabControl: $("tab-control"),
  automationBox: $("automation-box"),
  automationName: $("automation-name"),
  automationSteps: $("automation-steps"),
  automationHint: $("automation-hint"),
  automationRun: $("automation-run"),
  automationResult: $("automation-result"),
  messages: $("messages"),
  input: $("input"),
  send: $("send"),
  mic: $("mic"),
};

let currentPage = null;
let pendingAutomation = null;
let sending = false;
let browseGoal = null;
let browseRound = 0;
let browseTabId = null; // tab the agent loop drives — reused across rounds
const MAX_BROWSE_ROUNDS = 4;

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
// Header + page context
// --------------------------------------------------------------------------

async function refreshStatus() {
  const { data } = await call("status");
  const live = data?.route && data.route !== "offline";
  els.connDot.className = `dot ${live ? "ok" : "bad"}`;
  els.connDot.title = live ? "Connected" : "Disconnected";
  call("markRead");
}

els.settingsBtn.addEventListener("click", () => chrome.runtime.openOptionsPage());

async function refreshPage() {
  const { data } = await call("page");
  if (!data) return;
  const changed = data.tabId !== currentPage?.tabId;
  currentPage = data;
  els.pageTitle.textContent = data.title || data.url || "—";
  const host = hostOf(data.url || "");
  if (host) {
    const favicon = new URL(chrome.runtime.getURL("_favicon/"));
    favicon.searchParams.set("pageUrl", data.url);
    favicon.searchParams.set("size", "16");
    els.favicon.src = favicon.href;
    els.favicon.hidden = false;
  } else {
    els.favicon.hidden = true;
  }
  if (changed) {
    const state = await call("tabControlState", { tabId: data.tabId });
    els.tabControl.checked = !!state.data?.allowed;
    syncAutomationHint();
  }
}

els.tabControl.addEventListener("change", async () => {
  if (!currentPage) return;
  const res = await call("tabControl", { tabId: currentPage.tabId, allow: els.tabControl.checked });
  els.tabControl.checked = !!res.data?.allowed;
  syncAutomationHint();
});

// --------------------------------------------------------------------------
// Approved plans
// --------------------------------------------------------------------------

// Run an approved plan, then feed the step results back into the chat so the
// agent can continue toward the user's goal.
async function runPlan(plan) {
  const { ok, data, error } = await call("automation", {
    plan,
    tabId: browseTabId,
    controlTabId: els.tabControl.checked ? currentPage?.tabId : null,
  });
  if (data?.tabId) browseTabId = data.tabId;
  if (!ok || data?.error) {
    msg("sys", `Could not run it: ${error || data?.error}`);
    browseGoal = null;
    browseTabId = null;
    return;
  }
  els.automationResult.hidden = false;
  els.automationResult.textContent = describeResults(data?.results);
  await continueBrowse(plan, data);
}

// Turn executed steps into a compact observation the model can reason over.
function describeResults(results) {
  if (!Array.isArray(results)) return JSON.stringify(results).slice(0, 800);
  return results
    .map((r) => {
      const bits = [r.op];
      if (r.url) bits.push(r.url);
      if (r.selector) bits.push(r.selector);
      if (r.value !== undefined)
        bits.push(`→ ${String(r.value).slice(0, 200)}`);
      if (r.error) bits.push(`error: ${r.error}`);
      if (r.description) bits.push(r.description);
      return bits.join(" ");
    })
    .join("\n")
    .slice(0, 4000);
}

async function continueBrowse(plan, data) {
  if (!browseGoal) return;
  if (++browseRound > MAX_BROWSE_ROUNDS) {
    msg("sys", "Stopped after 4 rounds — the agent may need a nudge.");
    browseGoal = null;
    browseTabId = null;
    return;
  }
  const obs = attachBlock("automation results", [
    `Plan "${plan.name}" executed. Step results:`,
    describeResults(data?.results),
    `Original goal: ${browseGoal}`,
    "Continue: emit the next ```thoth-automation plan or the final answer.",
  ]);
  await ask(obs, { echo: false });
}

function syncAutomationHint() {
  const allowed = els.tabControl.checked;
  els.automationHint.hidden = allowed;
}

function showAutomation(plan) {
  pendingAutomation = plan;
  els.automationBox.hidden = false;
  $("automation-review").hidden = false;
  els.automationResult.hidden = true;
  els.automationName.textContent = plan.name;
  els.automationSteps.innerHTML = describePlan(plan)
    .map((s) => `<li>${esc(s)}</li>`)
    .join("");
  syncAutomationHint();
}

$("automation-dismiss").addEventListener("click", () => {
  els.automationBox.hidden = true;
  pendingAutomation = null;
  browseGoal = null;
  browseTabId = null; // user cancelled the loop
});
els.automationRun.addEventListener("click", async () => {
  if (!pendingAutomation) return;
  const plan = pendingAutomation;
  $("automation-review").hidden = true; // box morphs into the results card
  els.automationResult.hidden = false;
  els.automationResult.textContent = "Running…";
  pendingAutomation = null;
  await runPlan(plan);
});

// --------------------------------------------------------------------------
// Conversation
// --------------------------------------------------------------------------

async function send(text) {
  if (sending || !text.trim()) return;
  browseGoal = text.trim(); // the agent loop works toward this
  browseRound = 0;
  await ask(text, { echo: true });
}

// Core chat turn — shared by user messages and agent-loop continuations.
async function ask(text, { echo = false } = {}) {
  if (sending) return;
  sending = true;
  els.send.disabled = true;
  if (echo) msg("u", text);
  const pending = msg("a", "Thinking…", { pending: true });
  const { data: s } = await call("settings");
  const { ok, data, error } = await call("chat", {
    text: text.trim(),
    withPage: true,
    withTabs: false,
    withMemory: true,
    model: s?.model || "auto",
  });
  pending.remove();
  sending = false;
  els.send.disabled = false;
  if (ok) reply(data.text);
  else msg("sys", error || "Thoth is unavailable");
}

async function reply(text) {
  msg("a", text || "(empty reply)");
  const plan = extractAutomation(text);
  if (!plan?.ok) {
    browseGoal = null;
    browseTabId = null; // no plan → the agent is done
    browseRound = 0;
    return;
  }
  // Every plan is reviewed here; the grant decides where it may run.
  showAutomation(plan.plan);
}

async function loadHistory() {
  const { ok, data } = await call("history");
  if (!ok || !Array.isArray(data)) return;
  for (const m of data.slice(-20)) {
    const text =
      m.sender === "human"
        ? stripAttachments(m.text)
        : stripControlMarkers(m.text);
    if (text) msg(m.sender === "human" ? "u" : "a", text);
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
    els.input.value = message.selection
      ? `Using this selection: "${message.selection.slice(0, 300)}" — `
      : "";
    els.input.focus();
  } else if (message?.type === "panel:note") {
    call("saveMemory", { scope: "page" }).then(({ ok, error }) =>
      msg("sys", ok ? "Remembered." : error || "Could not save"),
    );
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
loadHistory();
setInterval(refreshStatus, 15_000);
setInterval(refreshPage, 3_000);
