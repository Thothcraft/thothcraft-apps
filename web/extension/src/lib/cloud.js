// Cloud Brain client — auth broker, account, device registry, off-LAN relay.
// Cloud owns identity + routing; it never stores personal content.

import { EdgeBrainError } from "./edge-client.js";

const DEFAULT_CLOUD = "https://api.thothcraft.com";

export function normalizeCloudEndpoint(value) {
  const raw = String(value || "").trim() || DEFAULT_CLOUD;
  return raw.replace(/\/+$/, "");
}

async function http(endpoint, path, { method = "GET", body, token, form } = {}) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  let payload;
  if (form) {
    headers["Content-Type"] = "application/x-www-form-urlencoded";
    payload = new URLSearchParams(form);
  } else if (body !== undefined) {
    headers["Content-Type"] = "application/json";
    payload = JSON.stringify(body);
  }
  const res = await fetch(`${endpoint}${path}`, {
    method,
    headers,
    body: payload,
    redirect: "manual",
  });
  const text = await res.text();
  let data;
  try {
    data = JSON.parse(text);
  } catch {
    data = text;
  }
  if (!res.ok) {
    const detail =
      (data && (data.detail || data.error_description || data.error)) ||
      `cloud ${res.status}`;
    const kind =
      res.status === 401 || res.status === 403 ? "credentials" : "unavailable";
    throw new EdgeBrainError(
      kind,
      typeof detail === "string" ? detail : JSON.stringify(detail),
    );
  }
  return data;
}

export function createCloudClient(endpoint) {
  const base = normalizeCloudEndpoint(endpoint);
  return {
    endpoint: base,

    // ---- OAuth broker (desktop sign-in contract) --------------------------

    authorizeUrl({ redirectUri, state, codeChallenge }) {
      const q = new URLSearchParams({
        provider: "google",
        redirect_uri: redirectUri,
        state,
        code_challenge: codeChallenge,
        code_challenge_method: "S256",
      });
      return `${base}/v1/auth/authorize?${q}`;
    },

    exchangeCode({ code, redirectUri, codeVerifier }) {
      return http(base, "/v1/auth/token", {
        method: "POST",
        form: {
          grant_type: "authorization_code",
          code,
          redirect_uri: redirectUri,
          code_verifier: codeVerifier,
          use_custom_token: "true",
        },
      });
    },

    // ---- Account ----------------------------------------------------------

    profile(token) {
      return http(base, "/api/profile", { token });
    },

    // ---- Device registry --------------------------------------------------

    registerDevice(token, device) {
      return http(base, "/api/device/register", {
        method: "POST",
        token,
        body: device,
      });
    },

    listDevices(token, { includeOffline = true } = {}) {
      return http(base, `/api/device/list?include_offline=${includeOffline}`, {
        token,
      });
    },

    deleteDevice(token, deviceId) {
      return http(base, `/api/device/${encodeURIComponent(deviceId)}`, {
        method: "DELETE",
        token,
      });
    },

    // ---- Off-LAN relay ----------------------------------------------------
    //
    // POST /v1/nodes/{device_id}/api {method,path,body} — forwarded verbatim
    // down the node's WSS tunnel (the same choke point portal/mobile use).
    // 503 "node offline" when the target holds no tunnel.

    async relay(token, deviceId, { method = "GET", path, body }) {
      const res = await fetch(
        `${base}/v1/nodes/${encodeURIComponent(deviceId)}/api`,
        {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${token}`,
            "x-thoth-source": "chrome-extension",
          },
          body: JSON.stringify({ method, path, body }),
          redirect: "manual",
        },
      );
      const text = await res.text();
      let data;
      try {
        data = JSON.parse(text);
      } catch {
        data = text;
      }
      if (!res.ok) {
        const detail = (data && data.detail) || `relay ${res.status}`;
        const kind =
          res.status === 503
            ? "unavailable"
            : res.status === 401 || res.status === 403
              ? "credentials"
              : "unavailable";
        throw new EdgeBrainError(
          kind,
          typeof detail === "string" ? detail : JSON.stringify(detail),
        );
      }
      return data;
    },
  };
}
