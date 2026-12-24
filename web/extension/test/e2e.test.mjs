/**
 * End-to-end: chrome stub + mock Edge Brain + the real service worker.
 * Drives tab events through the registered listeners and asserts what
 * reaches the Brain.
 */

import test from "node:test";
import assert from "node:assert/strict";
import { installChromeStub } from "./helpers/chrome-stub.mjs";
import { startMockBrain } from "./helpers/mock-brain.mjs";

const brain = await startMockBrain();
const chrome = installChromeStub();

// Configure the extension before the service worker reads settings.
chrome._storage.set("settings", {
  endpoint: brain.url,
  accessKey: brain.ACCESS_KEY,
  timelineKey: brain.ACCESS_KEY,
  deviceName: "testbrowser",
  sensing: true,
  recordTitles: true,
  notifications: true,
});

await import("../src/background.js");
await chrome.runtime.onInstalled.fire();

test.after(() => brain.server.close());

test("install wires menus, alarms and idle sensing", () => {
  const names = chrome._calls.map((c) => c[0]);
  assert.ok(names.includes("setPanelBehavior"));
  assert.ok(names.includes("idle.setDetectionInterval"));
  assert.deepEqual(
    chrome._calls.filter((c) => c[0] === "alarms.create").map((c) => c[1]),
    ["thoth-spool-flush", "thoth-context-poll", "thoth-browser-jobs"],
  );
  assert.equal(
    chrome._calls.filter((c) => c[0] === "contextMenus.create").length,
    9,
  );
});

test("status reports a connected Edge Brain", async () => {
  const res = await chrome.sendToBackground({ type: "status" });
  assert.equal(res.ok, true);
  assert.equal(res.data.connected, true);
  assert.equal(res.data.profile, "edge");
  assert.equal(res.data.route, "direct");
});

test("browsing produces timeline observations on flush", async () => {
  await chrome.openTab("https://github.com/thothcraft/brain", "brain repo");
  await chrome.openTab("https://arxiv.org/abs/1234", "paper"); // closes github segment

  // Idle closes the arxiv segment too.
  await new Promise((r) => setTimeout(r, 5));
  await chrome._listeners.get("idle.onStateChanged")("idle");

  // The flush alarm ships the spool to Edge Brain.
  await chrome._listeners.get("alarms.onAlarm")({ name: "thoth-spool-flush" });

  assert.ok(
    brain.received.observations.length >= 2,
    "expected >=2 observations",
  );
  const domains = brain.received.observations.map((o) => o.label.split(" ")[0]);
  assert.ok(domains.includes("github.com"));
  assert.ok(domains.includes("arxiv.org"));
  for (const obs of brain.received.observations) {
    assert.equal(obs.kind, "digital");
    assert.equal(obs.device, "testbrowser");
    assert.equal(obs.source_id, "chrome.active_tab");
    assert.ok(obs.duration_s >= 1);
    assert.equal(obs.category, undefined, "local-only field must not upload");
  }
});

test("chat round-trips through /v2/messages", async () => {
  const res = await chrome.sendToBackground({
    type: "chat",
    text: "hello thoth",
    withPage: false,
  });
  assert.equal(res.ok, true, res.error);
  assert.ok(res.data.text.endsWith("hello thoth"));
  const sent = brain.received.messages.at(-1).text;
  assert.ok(sent.endsWith("hello thoth"));
  assert.ok(sent.includes("thoth-automation")); // capability hint attached
});

test("timeline read returns the uploaded observations", async () => {
  const res = await chrome.sendToBackground({ type: "timeline", minutes: 60 });
  assert.equal(res.ok, true);
  assert.ok(res.data.minutes.length >= 2);
});

test("saveMemory writes a v3 memory", async () => {
  const res = await chrome.sendToBackground({
    type: "saveMemory",
    scope: "page",
  });
  assert.equal(res.ok, true, res.error);
  assert.equal(brain.received.memories.length, 1);
  assert.equal(brain.received.memories[0].source, "browser_extension");
});

test("delegate runs a local task on the Edge", async () => {
  const res = await chrome.sendToBackground({
    type: "delegate",
    prompt: "extract action items",
    scope: "page",
  });
  assert.equal(res.ok, true, res.error);
  assert.match(res.data.content, /extract action items/);
  assert.equal(brain.received.tasks[0].prompt, "extract action items");
});

test("rooms reflect occupancy", async () => {
  const res = await chrome.sendToBackground({ type: "rooms" });
  assert.equal(res.ok, true);
  assert.equal(res.data.rooms[0].room.occupancy, "occupied");
});

test("ingest-key-only mode ships observations without a session", async () => {
  const saved = chrome._storage.get("settings");
  chrome._storage.set("settings", { ...saved, accessKey: "" }); // collector credential only
  await chrome.sendToBackground({ type: "settingsSaved" });
  const before = brain.received.observations.length;
  await chrome.openTab("https://news.ycombinator.com", "HN");
  await new Promise((r) => setTimeout(r, 5));
  await chrome._listeners.get("windows.onFocusChanged")(chrome.windows.WINDOW_ID_NONE);
  await chrome._listeners.get("alarms.onAlarm")({ name: "thoth-spool-flush" });
  assert.ok(brain.received.observations.length > before);
  chrome._storage.set("settings", saved);
  await chrome.sendToBackground({ type: "settingsSaved" });
});

test("context poll does not notify on first sighting", async () => {
  const before = chrome._calls.filter(
    (c) => c[0] === "notifications.create",
  ).length;
  await chrome._listeners.get("alarms.onAlarm")({ name: "thoth-context-poll" });
  assert.equal(
    chrome._calls.filter((c) => c[0] === "notifications.create").length,
    before,
  );
});

test("wrong access key surfaces as a credentials error", async () => {
  const saved = chrome._storage.get("settings");
  chrome._storage.set("settings", { ...saved, accessKey: "wrong" });
  await chrome.sendToBackground({ type: "settingsSaved" }); // clears cached session
  const res = await chrome.sendToBackground({ type: "history" });
  assert.equal(res.ok, false);
  assert.equal(res.kind, "credentials");
  chrome._storage.set("settings", saved);
  await chrome.sendToBackground({ type: "settingsSaved" });
});

test("an approved plan runs in a tab only after control is allowed", async () => {
  const tab = await chrome.openTab("https://example.com/form", "form");
  const plan = { name: "go", steps: [{ op: "goto", url: "https://example.com/next" }] };
  const before = await chrome.sendToBackground({ type: "automation", plan, controlTabId: tab.id });
  assert.equal(before.data.ok, false); // assist default: advisory only
  assert.equal(chrome.tabs._tabs.get(tab.id).url, "https://example.com/form");

  const grant = await chrome.sendToBackground({ type: "tabControl", tabId: tab.id, allow: true });
  assert.equal(grant.data.allowed, true);
  const run = await chrome.sendToBackground({ type: "automation", plan, controlTabId: tab.id });
  assert.equal(run.ok, true);
  assert.equal(chrome.tabs._tabs.get(tab.id).url, "https://example.com/next");

  await chrome._listeners.get("tabs.onRemoved")(tab.id);
  const state = await chrome.sendToBackground({ type: "tabControlState", tabId: tab.id });
  assert.equal(state.data.allowed, false);
});
