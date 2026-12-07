import test from "node:test";
import assert from "node:assert/strict";
import { createRouter } from "../src/lib/conn.js";
import { startMockBrain } from "./helpers/mock-brain.mjs";
import { installChromeStub } from "./helpers/chrome-stub.mjs";

const chrome = installChromeStub();
const brain = await startMockBrain();
test.after(() => brain.server.close());

const settingsOf = (overrides = {}) => async () => ({
  endpoint: brain.url,
  cloudEndpoint: null,
  brainDeviceId: null,
  connectionDaemon: true,
  ...overrides,
});

test("direct route wins when the Edge Brain is LAN-reachable", async () => {
  const router = createRouter({
    getSettings: settingsOf(),
    getIdToken: async () => "id-token",
  });
  const r = await router.resolve(true);
  assert.equal(r.route, "direct");
  const health = await r.client.health();
  assert.equal(health.profile, "edge");
});

test("daemon route wins over direct when the native host replies", async () => {
  const seen = [];
  const nativeSend = (host, msg) => {
    seen.push({ host, msg });
    if (msg.type === "ping") return Promise.resolve({ ok: true });
    return Promise.resolve({
      status: 200,
      body: { status: "ok", profile: "edge" },
    });
  };
  const router = createRouter({
    getSettings: settingsOf(),
    getIdToken: async () => "id-token",
    nativeSend,
  });
  const r = await router.resolve(true);
  assert.equal(r.route, "daemon");
  assert.deepEqual(seen[0].msg, { type: "ping" });
  // Transport forwards api_request frames to the daemon host.
  const res = await r.client.request("v1/health");
  assert.equal((await res.json()).profile, "edge");
  assert.equal(seen[1].host, "com.thothcraft.daemon");
  assert.equal(seen[1].msg.type, "api_request");
  assert.equal(seen[1].msg.path, "/v1/health");
});

test("relay route is used when only the cloud tunnel is reachable", async () => {
  const router = createRouter({
    getSettings: settingsOf({
      endpoint: "http://127.0.0.1:1", // nothing listening
      cloudEndpoint: brain.url,
      brainDeviceId: "brain-1",
    }),
    getIdToken: async () => "id-token",
  });
  const r = await router.resolve(true);
  assert.equal(r.route, "relay");
  // The edge client still works — calls tunnel through /v1/nodes/{id}/api.
  const health = await r.client.health();
  assert.equal(health.profile, "edge");
});

test("offline when daemon, direct and relay all fail", async () => {
  const router = createRouter({
    getSettings: settingsOf({
      endpoint: "http://127.0.0.1:1",
      cloudEndpoint: brain.url,
      brainDeviceId: "offline-node", // mock returns 503 node offline
    }),
    getIdToken: async () => "id-token",
  });
  const r = await router.resolve(true);
  assert.equal(r.route, "offline");
  await assert.rejects(() => router.client(), /unreachable|reachable/);
});

test("daemon transport failure fails over to the next route", async () => {
  // daemon pings fine but drops every request — the cooldown must keep it
  // from winning the re-probe so the retry lands on direct.
  const nativeSend = (host, msg) => {
    if (msg.type === "ping") return Promise.resolve({ ok: true });
    return Promise.resolve(null); // shim hiccup — no reply frame
  };
  const router = createRouter({
    getSettings: settingsOf(),
    getIdToken: async () => "id-token",
    nativeSend,
  });
  const client = await router.client(); // resolves daemon
  const res = await client.request("v1/health"); // daemon fails → direct
  assert.equal((await res.json()).profile, "edge");
  assert.equal((await router.resolve()).route, "direct");
});

test("resolution is cached until invalidated", async () => {
  const router = createRouter({
    getSettings: settingsOf(),
    getIdToken: async () => "id-token",
  });
  const first = await router.resolve(true);
  const second = await router.resolve();
  assert.equal(first, second); // same cached object
  router.invalidate();
  const third = await router.resolve();
  assert.notEqual(first, third);
  assert.equal(third.route, "direct");
});

test("failover replays with re-minted credentials for the new route", async () => {
  // Daemon route gets token "" (daemon injects auth). Without re-minting,
  // the failover retry would send "" to the direct edge — a bogus 401.
  const nativeSend = (host, msg) => {
    if (msg.type === "ping") return Promise.resolve({ ok: true });
    return Promise.resolve(null);
  };
  let minted = 0;
  const router = createRouter({
    getSettings: settingsOf(),
    getIdToken: async () => "id-token",
    nativeSend,
    refreshToken: async () => {
      minted++;
      return "fresh-token";
    },
  });
  const client = await router.client(); // daemon
  // The facade wraps client calls — hit the client method directly with a
  // token arg like the real callers do.
  const res = await client.health("");
  assert.ok(minted > 0, "refreshToken must run before replaying on direct");
});
