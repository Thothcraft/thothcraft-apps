/**
 * Settings page — account, connectivity, sensing, privacy, AI, automation,
 * notifications, devices. Doubles as the first-run onboarding flow: sign in →
 * pick an Edge Brain → choose sensing permissions.
 */

import { EdgeBrainClient } from "../lib/edge-client.js";
import { DEFAULT_SETTINGS } from "../lib/store.js";

const FIELDS = [
  "endpoint",
  "cloudEndpoint",
  "accessKey",
  "timelineKey",
  "deviceName",
  "domainAllowlist",
  "domainBlocklist",
];
const CHECKS = [
  "sensing",
  "senseDomains",
  "senseTitles",
  "senseDuration",
  "senseTabs",
  "recordTitles",
  "capturePageContent",
  "notifications",
  "voice",
  "autoAttachPage",
  "attachTabs",
  "attachMemory",
  "connectionDaemon",
  "cloudFallback",
  "automationApproval",
];
const SELECTS = ["model", "automationMode"];

const $ = (id) => document.getElementById(id);
const statusEl = $("status");
const send = (type, payload = {}) =>
  chrome.runtime.sendMessage({ type, ...payload }).catch(() => null);

function setStatus(text, cls = "") {
  statusEl.textContent = text;
  statusEl.className = cls;
}

async function load() {
  const { settings = {} } = await chrome.storage.local.get("settings");
  const s = { ...DEFAULT_SETTINGS, ...settings };
  for (const f of FIELDS) $(f).value = s[f] ?? "";
  for (const c of CHECKS) $(c).checked = s[c] !== false;
  for (const sel of SELECTS) $(sel).value = s[sel] ?? "auto";
}

// --------------------------------------------------------------------------
// Account + onboarding
// --------------------------------------------------------------------------

async function renderAccount() {
  const body = $("account-body");
  const reply = await send("account");
  const account = reply?.data;
  const statusReply = await send("connStatus");
  const conn = statusReply?.data || {};

  $("route-state").textContent = conn.signedIn
    ? `${conn.route || "offline"} · ${conn.email || "signed in"}`
    : conn.route || "offline";
  $("route-state").className = `route${conn.route && conn.route !== "offline" ? " on" : ""}`;

  if (account?.email) {
    body.innerHTML = `
      <div class="account-row">
        ${account.photoUrl ? `<img class="avatar" src="${account.photoUrl}" alt="" />` : '<div class="avatar"></div>'}
        <div><div class="acct-name">${escapeHtml(account.displayName || account.email)}</div>
        <div class="acct-mail">${escapeHtml(account.email)}</div></div>
      </div>`;
  } else {
    body.innerHTML = `<p class="hint">Not signed in — chat, memory, tasks and remote relay need a Thothcraft account. Timeline ingest can still run key-only.</p>`;
  }
  return { account, conn };
}

async function renderOnboarding() {
  const { account, conn } = await renderAccount();
  const ob = $("onboarding");
  const body = $("onboard-body");
  const done = account?.refreshToken && conn.route && conn.route !== "offline";

  $("st1").className = `step${account?.refreshToken ? " on" : ""}`;
  $("st2").className = `step${account?.refreshToken && conn.route !== "offline" ? " on" : ""}`;
  $("st3").className = `step${done ? " on" : ""}`;

  if (done) {
    ob.style.display = "none";
    return;
  }
  ob.style.display = "";

  if (!account?.refreshToken) {
    body.innerHTML = `
      <div class="row">
        <button id="ob-signin" class="primary">Sign in with Google</button>
        <span class="hint">Uses the same Thothcraft account as the desktop and mobile apps.</span>
      </div>`;
    $("ob-signin").addEventListener("click", signInFlow);
    return;
  }

  // Signed in → brain discovery step.
  body.innerHTML = `<p class="hint">Discovering your Edge Brains…</p><div id="brain-list"></div>`;
  const listReply = await send("listBrains");
  const listEl = $("brain-list");
  const devices = listReply?.data || [];
  if (!devices.length) {
    listEl.innerHTML = `<p class="hint">No devices registered to this account yet. Set the Edge Brain address below — or sign in on the device that runs one.</p>`;
    return;
  }
  listEl.innerHTML = devices
    .map(
      (d) => `
      <div class="brain">
        <div class="name">${escapeHtml(d.name)}</div>
        <div class="meta">${escapeHtml(d.type || "device")} · ${d.online ? "online" : "offline"}</div>
        <button data-brain="${d.id}" data-name="${escapeHtml(d.name)}" class="ghost">Use</button>
      </div>`,
    )
    .join("");
  listEl.querySelectorAll("[data-brain]").forEach((b) =>
    b.addEventListener("click", async () => {
      await send("selectBrain", { deviceId: b.dataset.brain, name: b.dataset.name });
      renderOnboarding();
    }),
  );
}

async function signInFlow() {
  const btn = $("ob-signin");
  if (btn) {
    btn.disabled = true;
    btn.textContent = "Opening Google sign-in…";
  }
  const reply = await send("signIn");
  if (!reply?.ok) setStatus(reply?.error || "Sign-in failed", "bad");
  await renderOnboarding();
  await refreshDiagnostics();
}

// --------------------------------------------------------------------------
// Diagnostics + devices
// --------------------------------------------------------------------------

async function refreshDiagnostics() {
  const out = $("diagnostics");
  out.textContent = "Probing routes…";
  const reply = await send("connStatus");
  const c = reply?.data || {};
  const lines = [
    `Daemon: ${c.route === "daemon" ? "connected" : "not detected"}`,
    `Direct LAN: ${c.route === "direct" ? "connected" : "—"}`,
    `Cloud relay: ${c.route === "relay" ? "connected" : "—"}`,
    `Selected route: ${c.route || "offline"}`,
  ];
  out.textContent = lines.join(" · ");
}

async function renderDevice() {
  const { settings = {} } = await chrome.storage.local.get("settings");
  const id = settings.browserDeviceId;
  $("device-body").textContent = id
    ? `Registered as device “${settings.deviceName || "Chrome"}” (${id}).`
    : "This browser is not registered yet — it registers automatically at sign-in.";
}

// --------------------------------------------------------------------------
// Buttons
// --------------------------------------------------------------------------

$("save").addEventListener("click", async () => {
  const patch = {};
  for (const f of FIELDS) patch[f] = $(f).value.trim();
  for (const c of CHECKS) patch[c] = $(c).checked;
  for (const sel of SELECTS) patch[sel] = $(sel).value;
  await chrome.storage.local.set({ settings: patch });
  await send("settingsSaved");
  setStatus("Saved.", "ok");
});

$("test").addEventListener("click", async () => {
  setStatus("Checking…");
  try {
    const client = new EdgeBrainClient($("endpoint").value.trim());
    const health = await client.health();
    setStatus(`Edge Brain reachable (${health.profile || "edge"})`, "ok");
  } catch (err) {
    setStatus(err.message, "bad");
  }
});

$("signout").addEventListener("click", async () => {
  await send("signOut");
  setStatus("Signed out.", "ok");
  await renderOnboarding();
});

$("diagnose").addEventListener("click", refreshDiagnostics);

$("register-device").addEventListener("click", async () => {
  const reply = await send("registerDevice");
  setStatus(reply?.ok ? "Registered." : reply?.error || "Failed", reply?.ok ? "ok" : "bad");
  renderDevice();
});

$("revoke-device").addEventListener("click", async () => {
  const reply = await send("revokeDevice");
  setStatus(reply?.ok ? "Revoked." : reply?.error || "Failed", reply?.ok ? "ok" : "bad");
  renderDevice();
});

$("purge-local").addEventListener("click", async () => {
  if (!confirm("Delete this browser's local analytics and queued observations?")) return;
  const all = await chrome.storage.local.get(null);
  const keys = Object.keys(all).filter((k) => k === "spool" || k.startsWith("analytics:"));
  await chrome.storage.local.remove(keys);
  setStatus(`Deleted ${keys.length} local record${keys.length === 1 ? "" : "s"}.`, "ok");
});

function escapeHtml(s) {
  const el = document.createElement("span");
  el.textContent = s ?? "";
  return el.innerHTML;
}

load().then(renderOnboarding).then(refreshDiagnostics).then(renderDevice);
