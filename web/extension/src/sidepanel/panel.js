/**
 * Thothcraft sidebar — Chat / Timeline / Memory / Tasks.
 * All Brain calls go through the service worker; the worker picks the route
 * (daemon → direct → relay) — the panel only renders.
 */

import "../companion/workspace.js";
import { extractAutomation, describePlan } from "../lib/automation.js";
import { categorizeDomain, categoryLabel, hostOf } from "../lib/categorize.js";
import {
  stripControlMarkers,
  stripAttachments,
  attachBlock,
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
let browseGoal = null;
let browseRound = 0;
let browseTabId = null; // tab the agent loop drives — reused across rounds
const MAX_BROWSE_ROUNDS = 4;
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
    location.reload();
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

// Run an approved (or autonomous) plan, then feed the step results back
// into the chat so the agent can continue toward the user's goal.
async function runPlan(plan) {
  logTask(`Automation: ${plan.name}`, "running");
  const { ok, data, error } = await call("automation", {
    plan,
    tabId: browseTabId,
  });
  if (data?.tabId) browseTabId = data.tabId;
  const failed = !ok || data?.error;
  logTask(`Automation: ${plan.name}`, failed ? "failed" : "done");
  if (failed) {
    msg("sys", `Automation failed: ${error || data?.error}`);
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
  msg("sys", `Browsing… round ${browseRound}`);
  if (browseMessages) {
    // codex agent loop — results go back as a user turn in the conversation
    browseMessages.push({ role: "user", content: obs });
    sending = true;
    els.send.disabled = true;
    return browseTurn();
  }
  await ask(obs, { echo: false });
}

$("tasks-auto-run").addEventListener("click", async () => {
  if (!pendingAutomation) return;
  const plan = pendingAutomation;
  els.tasksAutoBox.hidden = true;
  pendingAutomation = null;
  await runPlan(plan);
});
$("tasks-auto-dismiss").addEventListener("click", () => {
  els.tasksAutoBox.hidden = true;
  pendingAutomation = null;
  browseGoal = null;
  browseTabId = null;
});

// --------------------------------------------------------------------------
// Chat
// --------------------------------------------------------------------------

// Scope is deliberately local to this panel and starts private on each open.
let personal = false;
let generation = 0;
let cursor = 0;
let pollTimer;
let personalRun = null;
let syncing = false;
let source = "browser";

function track(id) {
  personalRun = id;
  $("thoth-stop").hidden = !id;
  els.send.disabled = !!id;
}
async function syncPersonal(epoch, snapshot = false) {
  if (!personal || epoch !== generation || syncing) return;
  syncing = true;
  try {
    const result = snapshot ? await call("thothSnapshot") : await call("thothEvents", {after:cursor});
    if (!personal || epoch !== generation) return;
    if (!result.ok) {
      $("thoth-status").textContent = result.error || "Offline";
      return;
    }
    if (snapshot) {
      const { turns, seq, presence } = result.data;
      source = result.data.source || "browser";
      cursor = seq;
      $("thoth-status").textContent = "Edge Brain · " + presence;
      els.messages.replaceChildren();
      track(null);
      for (const turn of turns.slice(-20)) {
        if (turn.question) { const row = msg("u", turn.question); row.id = "user-" + turn.turn_id; }
        if (turn.answer) msg("a", turn.answer);
        if (["queued","streaming"].includes(turn.status) && turn.source === source) track(turn.turn_id);
        if (["error","interrupted"].includes(turn.status)) msg("sys",turn.status);
      }
      return;
    }
    let reload = false;
    for (const ev of result.data.events) {
      if (ev.seq <= cursor) continue;
      cursor = ev.seq;
      if (ev.type === "turn.accepted") {
        if (!document.getElementById("user-" + ev.turn_id)) {
          const row = msg("u", ev.data.text); row.id = "user-" + ev.turn_id;
        }
      } else if (ev.type === "presence") {
        $("thoth-status").textContent = "Edge Brain · " + ev.data.value;
      } else if (ev.type === "turn.delta") {
        let row = document.getElementById("stream-" + ev.turn_id);
        if (!row) {
          row = msg("a", "", { pending:true });
          row.id = "stream-" + ev.turn_id;
        }
        row.textContent += ev.data.text;
      } else if (["proactive","thread.cleared","turn.done","turn.error","turn.interrupted"].includes(ev.type)) {
        reload = true;
      }
    }
    if (reload) {
      syncing = false;
      await syncPersonal(epoch, true);
    }
  } finally {
    syncing = false;
  }
}
$("thoth-thread").addEventListener("change", async (event) => {
  if (sending) { event.target.value = personal ? "main" : "browser"; return; }
  const epoch = ++generation;
  personal = event.target.value === "main";
  void call("thothSelect", {enabled:personal});
  clearInterval(pollTimer);
  track(null);
  pendingAutomation = null;
  els.automationBox.hidden = true;
  browseMessages = null;
  els.input.value = "";
  els.messages.replaceChildren();
  $("thoth-personal").hidden = !personal;
  els.model.disabled = personal;
  els.attTabs.disabled = personal;
  els.attMemory.disabled = personal;
  els.attPage.checked = false;
  if (!personal) return loadHistory();
  $("thoth-status").textContent = "Connecting…";
  cursor = -1;
  await syncPersonal(epoch, true);
  if (epoch === generation) pollTimer = setInterval(() => syncPersonal(epoch, cursor < 0), 1000);
});
$("thoth-stop").addEventListener("click", async () => {
  if (personalRun) await call("thothStop", {turnId:personalRun});
});
$("thoth-share").addEventListener("click", async () => {
  if (!personal) return;
  const {data} = await call("page");
  if (!data?.url || !personal || !confirm("Send up to 4,000 characters from " + new URL(data.url).hostname + " to your Edge Brain?")) return;
  const result = await call("thothShare", {url:data.url,tabId:data.tabId,id:crypto.randomUUID()});
  if (personal) msg("sys", result.ok ? "Page shared with Thoth" : result.error);
});
async function send(text) {
  if (personal) {
    if (personalRun || !text.trim() || cursor < 0) return;
    const id = crypto.randomUUID();
    const epoch = generation;
    track(id);
    const row = msg("u",text); row.id = "user-" + id;
    const result = await call("thothSend", {text:text.trim(),turnId:id,withPage:els.attPage.checked});
    if (epoch === generation && !result.ok) {
      track(null);
      msg("sys",result.error || "Offline");
    }
    return;
  }
  if (sending || !text.trim()) return;
  browseGoal = text.trim(); // the agent loop works toward this
  browseRound = 0;
  if (els.model.value === "codex") return codexBrowse(text.trim());
  await ask(text, { echo: true });
}

// ---- Codex browsing agent (OpenAI-style completions → thoth-automation) ----

const BROWSE_SYSTEM = `You are a browsing agent driving the user's Chrome browser.
To act, reply with ONLY a fenced JSON plan — nothing else. The plan object
MUST have exactly this shape — key "steps", each step has key "op":
\`\`\`thoth-automation
{"name":"log in","steps":[
  {"op":"goto","url":"https://example.com/login"},
  {"op":"type","selector":"#username","value":"alice"},
  {"op":"type","selector":"#password","value":"secret"},
  {"op":"click","selector":"button[type=submit]"},
  {"op":"wait","ms":1500},
  {"op":"extract"}
]}
\`\`\`
Available ops and their fields:
  goto    {url}                    click  {selector}
  type    {selector, value}        press  {key, selector?}
  scroll  {selector?}              extract{selector?, attr?}
  wait    {ms} or {selector}
Rules: use the exact op names and field names above — never "actions",
"action", "open_url" or other invented keys. Prefer specific CSS selectors
(ids, names, placeholders). If the task names a page or site you must emit
a plan first — never answer from memory about a page you haven't visited.
After each plan runs, results arrive as a user message; emit the next
plan, or — once the goal is met — a plain-text final answer with NO plan
block.
The Chrome Web Store blocks all scripting — on store pages only goto works;
navigate for the user, never try to click there.`;

let browseMessages = null;

async function codexBrowse(goal) {
  sending = true;
  els.send.disabled = true;
  msg("u", goal);
  const { data: mems } = await call("memories", { limit: 10 }).catch(() => ({
    data: null,
  }));
  const memLines = (Array.isArray(mems) ? mems : [])
    .slice(0, 10)
    .map(
      (m) =>
        `- ${(m.metadata?.title || m.title || "memory")}: ` +
        `${(m.content || "").replace(/\s+/g, " ").slice(0, 400)}`,
    )
    .filter((l) => l.length > 12);
  browseMessages = [
    {
      role: "system",
      content:
        BROWSE_SYSTEM +
        (memLines.length
          ? "\n\nSaved memories you may use:\n" + memLines.join("\n")
          : ""),
    },
    { role: "user", content: goal },
  ];
  await browseTurn();
}

async function browseTurn() {
  const pending = msg("a", "Thinking…", { pending: true });
  const { ok, data, error } = await call("browse", {
    messages: browseMessages,
    withPage: true,
  });
  pending.remove();
  sending = false;
  els.send.disabled = false;
  if (!ok) {
    msg("sys", error || "Codex agent unavailable");
    browseGoal = null;
    browseTabId = null;
    return;
  }
  const text = data?.content || "";
  browseMessages.push({ role: "assistant", content: text });
  const plan = extractAutomation(text);
  const narrative = stripAttachments(
    text.replace(/```(?:thoth-automation|automation)?\s*\n[\s\S]*?```/g, ""),
  ).trim();
  msg(
    "a",
    plan?.ok
      ? narrative && !narrative.includes("{")
        ? narrative
        : `Proposing plan: ${plan.plan.name}`
      : narrative || text.slice(0, 400),
  );
  if (!plan?.ok) {
    // A malformed plan attempt gets nudged back for another try; plain
    // prose is the final answer and ends the loop. Exception: a
    // browse-bearing goal that never produced a plan — the model answered
    // from memory instead of actually going anywhere.
    const looksLikePlan =
      /thoth-automation|```|"(?:steps|actions|cmd|plan|tool_calls?)"/.test(
        text,
      );
    const skippedBrowsing =
      !looksLikePlan && browseRound === 0 && /https?:\/\//.test(browseGoal || "");
    if ((looksLikePlan || skippedBrowsing) && browseRound < MAX_BROWSE_ROUNDS) {
      browseRound++;
      browseMessages.push({
        role: "user",
        content: skippedBrowsing
          ? "You haven't browsed yet — you answered from memory. Emit the " +
            "fenced ```thoth-automation plan NOW — " +
            'key "steps", each step {"op":...} using ops goto/click/type/' +
            "press/scroll/extract/wait."
          : `Your reply was not a valid plan${plan?.reason ? ` (${plan.reason})` : ""}. ` +
            "Reply with ONLY the fenced ```thoth-automation JSON plan — " +
            'key "steps", each step {"op":...} using ops goto/click/type/' +
            "press/scroll/extract/wait — or a plain-text final answer.",
      });
      msg(
        "sys",
        skippedBrowsing
          ? "Model answered without browsing — nudging it to emit a plan…"
          : `Plan not usable${plan?.reason ? ` — ${plan.reason}` : ""}; retrying…`,
      );
      sending = true;
      els.send.disabled = true;
      return browseTurn();
    }
    browseGoal = null;
    browseTabId = null; // final answer — done
    browseRound = 0;
    if (plan?.reason) msg("sys", `Plan not usable: ${plan.reason}`);
    return;
  }
  const { data: s } = await call("settings");
  const mode = s?.automationMode || "assist";
  if (mode === "autonomous") {
    msg("sys", `Running “${plan.plan.name}” (autonomous)…`);
    await runPlan(plan.plan);
  } else {
    showAutomation(plan.plan); // interactive: approve; assist: advisory
  }
}

// Core chat turn — shared by user messages and agent-loop continuations.
async function ask(text, { echo = false } = {}) {
  if (sending) return;
  sending = true;
  els.send.disabled = true;
  if (echo) msg("u", text);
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

async function reply(text) {
  msg("a", text || "(empty reply)");
  const plan = extractAutomation(text);
  if (!plan?.ok) {
    browseGoal = null;
    browseTabId = null; // no plan → the agent is done
    browseRound = 0;
    return;
  }
  const { data: s } = await call("settings");
  const mode = s?.automationMode || "assist";
  if (mode === "autonomous") {
    msg("sys", `Running “${plan.plan.name}” (autonomous)…`);
    await runPlan(plan.plan);
  } else {
    showAutomation(plan.plan); // interactive: approval card; assist: advisory
  }
}

async function loadHistory() {
  const epoch = generation;
  const { ok, data } = await call("history");
  if (personal || generation !== epoch) return;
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
  $("automation-review").hidden = false;
  els.automationResult.hidden = true;
  els.automationName.textContent = plan.name;
  els.automationSteps.innerHTML = describePlan(plan)
    .map((s) => `<li>${esc(s)}</li>`)
    .join("");
}

$("automation-dismiss").addEventListener("click", () => {
  els.automationBox.hidden = true;
  pendingAutomation = null;
  browseGoal = null;
  browseTabId = null; // user cancelled the loop
});
$("automation-run").addEventListener("click", async () => {
  if (!pendingAutomation) return;
  const plan = pendingAutomation;
  $("automation-review").hidden = true; // box morphs into the results card
  els.automationResult.hidden = false;
  els.automationResult.textContent = "Running…";
  pendingAutomation = null;
  await runPlan(plan);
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
  if (message?.type?.startsWith("panel:")) showTools();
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

let unmount;
function showTools() {
  unmount?.();
  unmount = null;
  document.body.classList.remove("workspace");
}
function showWorkspace() {
  document.body.classList.add("workspace");
  const id = localStorage.getItem("companion.id") || crypto.randomUUID();
  localStorage.setItem("companion.id", id);
  unmount = globalThis.mountThoth($("workspace"), {
    id, name: "Chrome", kind: "chrome", css: "../companion/workspace.css",
    avatar: "../companion/thoth.webp", city: "../companion/city.webp",
    advanced: showTools,
    page: async () => {
      const reply = await call("thothReadPage");
      const page = reply.data;
      const text = page?.selection?.trim() || page?.text?.trim();
      if (!reply.ok || page?.restricted || !text) {
        throw new Error("Open a readable page or select some text first.");
      }
      return { title: (page.title || "Shared page").slice(0, 300), text: text.slice(0, 12000) };
    },
    request: async (body) => {
      const reply = await call("thothWorkspace", { body });
      if (!reply.ok) throw new Error(reply.error);
      return reply.data;
    },
    google: (url) => {
      if (new URL(url).origin !== "https://accounts.google.com") throw new Error("Invalid sign-in link");
      return chrome.tabs.create({ url });
    },
  });
}
$("back-to-workspace").addEventListener("click", showWorkspace);
showWorkspace();

chrome.windows.getCurrent().then(async ({id}) => {
  const key = "thothFocus." + id;
  function consume(command) {
    if (!command) return;
    void chrome.storage.session.remove(key);
    if (Date.now() - command.at > 10000) return;
    if (!unmount) showWorkspace();
    $("workspace").dispatchEvent(new CustomEvent("thoth-focus", {detail:command.focus}));
  }
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === "session") consume(changes[key]?.newValue);
  });
  consume((await chrome.storage.session.get(key))[key]);
});
