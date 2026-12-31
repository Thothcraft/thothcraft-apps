// Connection router — picks the best available route to the Edge Brain.
//
//   Priority  Route       Transport
//   1         daemon      Chrome Native Messaging → desktop app proxy
//   2         direct      HTTPS (or loopback http) fetch to the Edge Brain
//   3         relay       Cloud Brain REST→WS tunnel: POST /v1/nodes/{id}/api
//   4         offline     queue + retry
//
// Each route is expressed as a fetchImpl injected into EdgeBrainClient, so
// the whole API surface (chat, memory, tasks, rooms, files, voice) runs
// over whichever route is live without per-call branching.

import {
  EdgeBrainClient,
  EdgeBrainError,
  normalizeEndpoint,
} from "./edge-client.js";
import { createCloudClient } from "./cloud.js";

const DAEMON_HOST = "com.thothcraft.daemon";
const PROBE_TIMEOUT_MS = 4000;
const ROUTE_TTL_MS = 45_000;

function b64decode(b64) {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

// fetch-Response-shaped object for non-fetch transports.
function responseShim({ status = 200, body, bodyB64, contentType }) {
  const isB64 = typeof bodyB64 === "string";
  const bytes = isB64 ? b64decode(bodyB64) : null;
  const text = isB64
    ? new TextDecoder().decode(bytes)
    : typeof body === "string"
      ? body
      : JSON.stringify(body ?? null);
  return {
    status,
    ok: status >= 200 && status < 300,
    headers: new Headers(
      contentType ? { "content-type": contentType } : undefined,
    ),
    async json() {
      return JSON.parse(text);
    },
    async text() {
      return text;
    },
    async arrayBuffer() {
      return bytes ? bytes.buffer : new TextEncoder().encode(text).buffer;
    },
  };
}

function urlPath(url) {
  const u = new URL(url);
  return u.pathname.replace(/^\/+/, "") + u.search;
}

async function withTimeout(promise, ms, label) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`${label} timed out`)), ms);
  });
  try {
    return await Promise.race([promise, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

// ---- Route transports -----------------------------------------------------

function directFetch(endpoint) {
  return (url, init) => fetch(url, init);
}

function daemonFetch(nativeSend) {
  return async (url, init = {}) => {
    const send = nativeSend(DAEMON_HOST, {
      type: "api_request",
      method: (init.method || "GET").toUpperCase(),
      path: `/${urlPath(url)}`,
      headers: init.headers || {},
      body: init.body !== undefined ? init.body : null,
    });
    // Honor the caller's AbortSignal — without it a client timeout fires
    // but the request silently continues to the shim's socket timeout.
    const reply = init.signal
      ? await Promise.race([
          send,
          new Promise((_, reject) =>
            init.signal.addEventListener(
              "abort",
              () => reject(new DOMException("Aborted", "AbortError")),
              { once: true },
            ),
          ),
        ])
      : await send;
    if (!reply) {
      throw new EdgeBrainError("network", "Desktop daemon gave no reply");
    }
    if (typeof reply.status !== "number") {
      // The daemon answered but the edge didn't — the request was proxied
      // and failed upstream. That is a brain error, not a route death:
      // failing over would just hit the same brain on a different path.
      throw new EdgeBrainError(
        "unavailable",
        `Desktop daemon: ${reply.error || "edge request failed"}`,
      );
    }
    return responseShim(reply);
  };
}

function relayFetch(cloud, deviceId, getToken) {
  return async (url, init = {}) => {
    if (init.body instanceof FormData || init.body instanceof Blob) {
      throw new EdgeBrainError(
        "unavailable",
        "File and audio uploads need a direct or daemon connection",
      );
    }
    let body = init.body;
    if (typeof body === "string") {
      try {
        body = JSON.parse(body);
      } catch {
        /* opaque string body */
      }
    }
    const token = await getToken();
    const data = await cloud.relay(token, deviceId, {
      method: (init.method || "GET").toUpperCase(),
      path: `/${urlPath(url)}`,
      body: body ?? null,
    });
    return responseShim({ status: 200, body: data });
  };
}

// ---- Router ---------------------------------------------------------------

export function createRouter({
  getSettings,
  getIdToken, // () => Promise<string>  — Firebase ID token
  fetchImpl,
  nativeSend, // (host, msg) => Promise<reply> — wraps chrome.runtime.sendNativeMessage
  refreshToken, // () => Promise<string> — re-mint credentials for the new route
} = {}) {
  const direct = fetchImpl || ((...args) => fetch(...args));
  let resolved = null; // { route, client, detail, at }
  let daemonDownUntil = 0; // transport failure cooldown

  async function probeDaemon(settings) {
    if (
      settings.connectionDaemon === false ||
      !nativeSend ||
      Date.now() < daemonDownUntil
    )
      return null;
    // Two quick attempts — a daemon mid-request can drop a transient probe,
    // and we don't want one blip to forfeit the preferred route.
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const reply = await withTimeout(
          nativeSend(DAEMON_HOST, { type: "ping" }),
          PROBE_TIMEOUT_MS,
          "daemon ping",
        );
        if (!reply || reply.ok === false) return null;
        return { detail: "desktop daemon" };
      } catch {
        if (attempt === 0)
          await new Promise((r) => setTimeout(r, 300));
      }
    }
    return null;
  }

  async function probeDirect(settings) {
    if (!settings.endpoint) return null;
    let base;
    try {
      base = normalizeEndpoint(settings.endpoint);
    } catch {
      return null;
    }
    try {
      const res = await withTimeout(
        direct(`${base}/v1/health`, { redirect: "manual" }),
        PROBE_TIMEOUT_MS,
        "edge health",
      );
      if (!res.ok) return null;
      const data = await res.json().catch(() => ({}));
      return { detail: data.profile === "edge" ? "local connection" : "direct" };
    } catch {
      return null;
    }
  }

  async function probeRelay(settings) {
    if (!settings.brainDeviceId || !settings.cloudEndpoint) return null;
    try {
      const cloud = createCloudClient(settings.cloudEndpoint);
      const token = await getIdToken();
      await withTimeout(
        cloud.relay(token, settings.brainDeviceId, {
          method: "GET",
          path: "/v1/health",
        }),
        PROBE_TIMEOUT_MS,
        "cloud relay",
      );
      return { detail: "cloud relay" };
    } catch (err) {
      if (err?.kind === "credentials") throw err; // re-sign-in needed — surface it
      return null;
    }
  }

  async function resolve(force = false) {
    const now = Date.now();
    const settings = await getSettings();
    // When the daemon is configured but lost the probe, recheck it sooner
    // than the normal TTL — a cold-start hiccup shouldn't stick for 45s.
    const ttl =
      resolved &&
      resolved.route !== "daemon" &&
      settings?.connectionDaemon !== false
        ? Math.min(ROUTE_TTL_MS, 10_000)
        : ROUTE_TTL_MS;
    if (!force && resolved && now - resolved.at < ttl) return resolved;

    if (await probeDaemon(settings)) {
      resolved = {
        route: "daemon",
        detail: "desktop daemon",
        at: now,
        client: new EdgeBrainClient("https://daemon.local", {
          fetchImpl: daemonFetch(nativeSend),
        }),
      };
      return resolved;
    }
    const directHit = await probeDirect(settings);
    if (directHit) {
      resolved = {
        route: "direct",
        detail: directHit.detail,
        at: now,
        client: new EdgeBrainClient(settings.endpoint, { fetchImpl: direct }),
      };
      return resolved;
    }
    if (await probeRelay(settings)) {
      resolved = {
        route: "relay",
        detail: "cloud relay",
        at: now,
        client: new EdgeBrainClient("https://relay.local", {
          fetchImpl: relayFetch(
            createCloudClient(settings.cloudEndpoint),
            settings.brainDeviceId,
            getIdToken,
          ),
        }),
      };
      return resolved;
    }
    resolved = { route: "offline", detail: "offline", at: now, client: null };
    return resolved;
  }

  // A transport-level failure ("network" — no reply, unreachable) means the
  // request almost certainly never reached the brain, so it is safe to drop
  // the cached route, re-probe, and retry once on the fallback route. HTTP
  // errors already carry a status — the request was delivered; never retried.
  function resilient(client) {
    return new Proxy(client, {
      get(target, prop) {
        const v = target[prop];
        if (typeof v !== "function" || prop.startsWith("_")) return v;
        return async (...args) => {
          try {
            return await v.apply(target, args);
          } catch (err) {
            // A credentials failure on a non-daemon route while the daemon
            // is configured usually means the probe blinked (cold start,
            // busy daemon) — force one re-resolve and retry on the daemon
            // before surfacing a sign-in error.
            if (
              err?.kind === "credentials" &&
              refreshToken &&
              nativeSend &&
              resolved?.route !== "daemon"
            ) {
              const s = await getSettings().catch(() => null);
              if (s && s.connectionDaemon !== false) {
                resolved = null;
                const next = await resolve(true).catch(() => null);
                if (next?.route === "daemon" && next.client) {
                  if (typeof args[0] === "string")
                    args[0] = await refreshToken();
                  return next.client[prop](...args);
                }
              }
            }
            if (err?.kind !== "network") throw err;
            // A lost reply can follow a successful launch, switch or unpair.
            // Re-probe the route next time without replaying an owner command.
            if (prop === "companion" && !["sync", "timeline", "city"].includes(args[1]?.action)) {
              resolved = null;
              throw err;
            }
            // A daemon that pings but drops requests would win the re-probe
            // again — cool it down so the retry lands on a different route.
            if (resolved?.route === "daemon") daemonDownUntil = Date.now() + 60_000;
            resolved = null;
            const next = await resolve(true);
            if (!next.client || next.client === target) throw err;
            // Credentials are route-specific (daemon injects its own, so
            // callers pass ""). Re-mint before replaying on the new route —
            // otherwise a daemon's "" token reaches the direct edge → 401.
            if (refreshToken && typeof args[0] === "string")
              args[0] = await refreshToken();
            return next.client[prop](...args);
          }
        };
      },
    });
  }

  async function client() {
    const r = await resolve();
    if (!r.client) {
      throw new EdgeBrainError(
        "unavailable",
        "No Brain route is reachable — check connectivity settings",
      );
    }
    return resilient(r.client);
  }

  function invalidate() {
    resolved = null;
  }

  return { resolve, client, invalidate };
}
