import { EdgeBrainClient } from "../lib/edge-client.js";
import { DEFAULT_SETTINGS } from "../lib/store.js";

const FIELDS = [
  "endpoint",
  "accessKey",
  "timelineKey",
  "deviceName",
  "domainAllowlist",
];
const CHECKS = [
  "sensing",
  "recordTitles",
  "notifications",
  "voice",
  "autoAttachPage",
];
const $ = (id) => document.getElementById(id);
const statusEl = $("status");

function setStatus(text, cls = "") {
  statusEl.textContent = text;
  statusEl.className = cls;
}

async function load() {
  const { settings = {} } = await chrome.storage.local.get("settings");
  const s = { ...DEFAULT_SETTINGS, ...settings };
  for (const f of FIELDS) $(f).value = s[f] ?? "";
  for (const c of CHECKS) $(c).checked = s[c] !== false;
}

$("save").addEventListener("click", async () => {
  const patch = {};
  for (const f of FIELDS) patch[f] = $(f).value.trim();
  for (const c of CHECKS) patch[c] = $(c).checked;
  await chrome.storage.local.set({ settings: patch });
  await chrome.runtime.sendMessage({ type: "settingsSaved" }).catch(() => {});
  setStatus("Saved — session re-minted on next call.", "ok");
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

load();
