/**
 * Toolbar popup — status at a glance + quick actions.
 */

import { categorizeDomain, categoryLabel, hostOf } from "../lib/categorize.js";

const $ = (id) => document.getElementById(id);
const els = {
  dot: $("dot"),
  statusName: $("status-name"),
  statusDetail: $("status-detail"),
  badge: $("badge"),
  signedOut: $("signed-out"),
  signIn: $("sign-in"),
  sensingRow: $("sensing-row"),
  sensing: $("sensing"),
  page: $("page"),
  activity: $("activity"),
  ask: $("ask"),
  save: $("save"),
  task: $("task"),
  dashboard: $("dashboard"),
  tasksCount: $("tasks-count"),
  unread: $("unread"),
  openSidebar: $("open-sidebar"),
  settings: $("settings"),
};

const call = (type, payload = {}) =>
  new Promise((resolve) => {
    chrome.runtime.sendMessage({ type, ...payload }, (reply) => {
      if (chrome.runtime.lastError)
        resolve({ ok: false, error: chrome.runtime.lastError.message });
      else resolve(reply || { ok: false, error: "no response" });
    });
  });

const ROUTE_LABEL = {
  daemon: "Desktop connection",
  direct: "Local connection",
  relay: "Cloud connection",
  offline: "Offline",
};

async function refresh() {
  const [{ data: st }, { data: page }, { data: s }] = await Promise.all([
    call("status"),
    call("page"),
    call("settings"),
  ]);

  const route = st?.route || "offline";
  const live = route !== "offline";
  els.dot.className = `dot ${live ? "ok" : "bad"}`;
  els.badge.className = `badge ${live ? "ok" : "bad"}`;
  els.badge.textContent = live ? "Connected" : "Offline";
  els.statusName.textContent = st?.signedIn
    ? st.account?.displayName || st.account?.email || "Edge Brain"
    : "Edge Brain";
  els.statusDetail.textContent =
    st?.signedIn || live
      ? ROUTE_LABEL[route]
      : (st?.error || "Not signed in");

  els.signedOut.hidden = Boolean(st?.signedIn || st?.connected);

  // Page + activity facts.
  const host = hostOf(page?.url || "");
  els.page.textContent = page?.title || host || "—";
  els.activity.textContent = host ? categoryLabel(categorizeDomain(host)) : "—";

  // Sensing switch mirrors settings.
  const on = s?.sensing !== false;
  els.sensing.setAttribute("aria-checked", String(on));

  // Unread notifications counter (tracked by the worker).
  const unread = st?.unread || 0;
  if (unread > 0) {
    els.unread.hidden = false;
    els.unread.textContent = `${unread} unread notification${unread === 1 ? "" : "s"}`;
  }
}

els.sensing.addEventListener("click", async () => {
  const on = els.sensing.getAttribute("aria-checked") !== "true";
  els.sensing.setAttribute("aria-checked", String(on));
  const { data: s } = await call("settings");
  await call("saveSettings", { ...s, sensing: on });
  await call("settingsSaved");
});

els.signIn.addEventListener("click", async () => {
  els.signIn.disabled = true;
  els.signIn.textContent = "Opening sign-in…";
  const { ok, error } = await call("signIn");
  els.signIn.disabled = false;
  els.signIn.textContent = ok
    ? "Signed in"
    : error || "Sign-in failed — try again";
  refresh();
});

els.settings.addEventListener("click", () => chrome.runtime.openOptionsPage());

async function openPanel(focus) {
  const [tab] = await chrome.tabs.query({
    active: true,
    lastFocusedWindow: true,
  });
  if (tab?.windowId) {
    // The request may arrive before the side panel has finished loading.
    await Promise.all([
      chrome.sidePanel.open({ windowId: tab.windowId }),
      chrome.storage.session.set({ ["thothFocus." + tab.windowId]: { focus, at: Date.now() } }),
    ]);
  }
  window.close();
}

els.openSidebar.addEventListener("click", () => openPanel("timeline"));
els.ask.addEventListener("click", () => openPanel("chat"));
els.task.addEventListener("click", () => openPanel("task"));
els.save.addEventListener("click", async () => {
  els.save.textContent = "Saving…";
  const { ok, error } = await call("saveMemory", { scope: "page" });
  els.save.textContent = ok ? "Saved ✓" : error || "Failed";
  setTimeout(() => (els.save.textContent = "Save Page"), 1500);
});
els.dashboard.addEventListener("click", () => chrome.runtime.openOptionsPage());

refresh();
