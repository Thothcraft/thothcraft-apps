/**
 * EdgeBrainClient — talks to a Thothcraft Local Brain (server/edge.py).
 *
 * Endpoint policy matches the macOS companion (EdgeTimelineClient.swift):
 * https anywhere, http only on loopback. No credentials, query or fragment
 * in the endpoint URL.
 */

export class EdgeBrainError extends Error {
  constructor(kind, message) {
    super(message);
    this.name = "EdgeBrainError";
    this.kind = kind; // credentials | malformed | unavailable | network
  }
}

export function normalizeEndpoint(raw) {
  if (typeof raw !== "string")
    throw new EdgeBrainError("malformed", "Enter the Edge Brain address");
  const text = raw.trim().replace(/\/+$/, "");
  let url;
  try {
    url = new URL(text);
  } catch {
    throw new EdgeBrainError(
      "malformed",
      "The Edge Brain address is not a valid URL",
    );
  }
  const loopback = ["localhost", "127.0.0.1", "::1"].includes(url.hostname);
  const secure =
    url.protocol === "https:" || (url.protocol === "http:" && loopback);
  if (
    !secure ||
    url.username ||
    url.password ||
    url.search ||
    url.hash ||
    !url.hostname
  ) {
    throw new EdgeBrainError(
      "malformed",
      "Use https://host or http://localhost — no credentials, query or fragment",
    );
  }
  return url.origin;
}

export class EdgeBrainClient {
  constructor(endpoint, { fetchImpl } = {}) {
    this.endpoint = normalizeEndpoint(endpoint);
    this.fetch = fetchImpl || ((...args) => fetch(...args));
  }

  async request(
    path,
    { token, method = "GET", body, headers = {}, timeout = 15_000 } = {},
  ) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeout);
    const init = { method, headers: { ...headers }, signal: controller.signal, redirect: "error" };
    if (token) init.headers.Authorization = `Bearer ${token}`;
    if (body !== undefined) {
      if (body instanceof FormData || body instanceof Blob) {
        init.body = body;
      } else {
        init.headers["Content-Type"] = "application/json";
        init.body = JSON.stringify(body);
      }
    }
    let response;
    try {
      response = await this.fetch(`${this.endpoint}/${path}`, init);
    } catch (err) {
      throw new EdgeBrainError(
        "network",
        `Edge Brain unreachable: ${err.message}`,
      );
    } finally {
      clearTimeout(timer);
    }
    if (response.status === 401 || response.status === 403) {
      throw new EdgeBrainError("credentials", "Sign in to Edge Brain again");
    }
    if (response.status < 200 || response.status >= 300) {
      let detail = "";
      try {
        const data = await response.json();
        detail = typeof data.detail === "string" ? `: ${data.detail}` : "";
      } catch {
        /* non-JSON error body */
      }
      throw new EdgeBrainError(
        "unavailable",
        `Edge Brain returned ${response.status}${detail}`,
      );
    }
    return response;
  }

  async json(path, options) {
    const response = await this.request(path, options);
    return response.json();
  }

  /** Edge Brain liveness — no auth. */
  health() {
    return this.json("v1/health", { timeout: 8_000 });
  }

  /** Exchange the local access key for a 12 h bearer token. */
  async session(secret) {
    const data = await this.json("v1/edge/session", {
      method: "POST",
      body: { secret },
    });
    if (!data.access_token)
      throw new EdgeBrainError("malformed", "Edge Brain returned no token");
    return data.access_token;
  }

  account(token) {
    return this.json("v1/edge/account", { token });
  }

  /** Unified timeline: per-minute buckets plus generated context reports. */
  timeline(token, { minutes = 60, end } = {}) {
    const params = new URLSearchParams({ minutes: String(minutes) });
    if (end) params.set("end", end);
    return this.json(`v1/local/timeline?${params}`, { token, timeout: 20_000 });
  }

  /**
   * Digital activity sensing. Observations are the same shape the macOS
   * collector and Room1 nodes write: {id, ts, kind, device, label, ...}.
   * A timelineKey sends X-Timeline-Key; otherwise the bearer token is used.
   */
  ingestObservations({ token, timelineKey }, observations) {
    const headers = {};
    const auth = {};
    if (timelineKey) headers["X-Timeline-Key"] = timelineKey;
    else auth.token = token;
    return this.json("v1/local/timeline/observations", {
      method: "POST",
      headers,
      body: { observations },
      timeout: 20_000,
      ...auth,
    });
  }

  /** Legacy /v1/activity path — also projected into the timeline by Edge. */
  postActivity(token, events) {
    return this.json("v1/activity", {
      token,
      method: "POST",
      body: { events },
    });
  }

  // -- chat ---------------------------------------------------------------

  companion(token, body) {
    return this.json("v1/thoth/companion", { token, method: "POST", body, timeout: 42000 });
  }

  thothState(token) {
    return this.json("v1/thoth/state", { token });
  }

  thothInterrupt(token, turnId) {
    return this.json("v1/thoth/interrupt", {
      token, method: "POST", body: { turn_id: turnId },
    });
  }

  thoth(token, text, turnId, context, source = "browser") {
    return this.json("v1/thoth/turns", {
      token, method: "POST",
      body: { turn_id: turnId, source, thread_id: "main", text, context },
    });
  }

  thothEvents(token, after) {
    const params = new URLSearchParams({ poll: "true", after: String(after) });
    return this.json("v1/thoth/events?" + params, { token });
  }

  shareForResearch(token, content, id) {
    return this.json("v1/thoth/observations", {
      token, method: "POST",
      body: { id, kind: "page", source: "browser", content, significant: true },
    });
  }

  /** Shared transcript the app/hub also read. */
  messages(token, { limit = 30, chatSessionId = "browser" } = {}) {
    const params = new URLSearchParams({
      limit: String(limit),
      chat_session_id: chatSessionId,
    });
    return this.json(`v2/messages?${params}`, { token });
  }

  /**
   * POST /v2/messages answers with `\n\n`-delimited frames. The terminal
   * `done:` frame carries base64 JSON; `error:` frames are raw JSON.
   * Returns { id, text } of the assistant reply.
   */
  async sendMessage(
    token,
    { text, chatSessionId = "browser", context, fileIds, reasoningEffort } = {},
  ) {
    const params = new URLSearchParams({ chat_session_id: chatSessionId });
    const response = await this.request(`v2/messages?${params}`, {
      token,
      method: "POST",
      body: {
        text,
        ...(context ? { context } : {}),
        ...(fileIds?.length ? { file_ids: fileIds } : {}),
        ...(reasoningEffort ? { reasoning_effort: reasoningEffort } : {}),
      },
      timeout: 190_000, // local model turns can run for minutes
    });
    const raw = await response.text();
    return parseMessageStream(raw);
  }

  /**
   * OpenAI-compatible local inference on the edge (POST /v2/chat/completions).
   * Forwards messages verbatim — the caller owns the system prompt. Used by
   * the codex browsing agent (structured plan output, no /v2/messages policy).
   */
  async chatCompletions(token, { messages, maxTokens } = {}) {
    const data = await this.json("v2/chat/completions", {
      token,
      method: "POST",
      body: {
        messages,
        stream: false,
        ...(maxTokens ? { max_tokens: maxTokens } : {}),
      },
      timeout: 300_000,
    });
    const message = data?.choices?.[0]?.message ?? {
      role: "assistant",
      content: "",
    };
    return { ...message, content: stripControlMarkers(message.content || "") };
  }

  /** Knowledge base file upload (UTF-8 text, server caps at 50 KB / 8 files). */
  async uploadChatFile(token, { name, text, mimeType = "text/plain" }) {
    const form = new FormData();
    form.append("files", new Blob([text], { type: mimeType }), name);
    const data = await this.json("v2/files", {
      token,
      method: "POST",
      body: form,
    });
    return Array.isArray(data) ? data[0] : data;
  }

  // -- web memory ---------------------------------------------------------

  memories(token, { limit = 100, offset = 0 } = {}) {
    return this.json(`v3/memories?limit=${limit}&offset=${offset}`, { token });
  }

  createMemory(token, doc) {
    return this.json("v3/memories", { token, method: "POST", body: doc });
  }

  deleteMemory(token, memoryId) {
    return this.json(`v3/memories/${encodeURIComponent(memoryId)}`, {
      token,
      method: "DELETE",
    });
  }

  // -- task delegation ------------------------------------------------------

  /** Runs a file-assisted task on the Edge's configured local model. */
  runLocalTask(token, { prompt, inputs = [] }) {
    return this.json("v1/local-tasks/run", {
      token,
      method: "POST",
      body: { prompt, inputs },
      timeout: 190_000,
    });
  }

  // -- browser jobs -----------------------------------------------------------

  /** Claim the next browser job queued on the Edge (long-poll). */
  browserJobNext(token, { wait = 25, device = "chrome" } = {}) {
    return this.json(
      `v1/browser-jobs/next?wait=${wait}&device=${encodeURIComponent(device)}`,
      { token, timeout: wait * 1000 + 10_000 },
    );
  }

  /** Report a browser job's outcome back to the Edge. */
  browserJobResult(token, jobId, result) {
    return this.json(`v1/browser-jobs/${encodeURIComponent(jobId)}/result`, {
      token,
      method: "POST",
      body: result,
      timeout: 30_000,
    });
  }

  // -- smart home -----------------------------------------------------------

  devices(token) {
    return this.json("v1/devices", { token });
  }

  rooms(token) {
    return this.json("v1/rooms", { token });
  }

  nodeRoom(token, deviceId) {
    return this.json(`v1/nodes/${encodeURIComponent(deviceId)}/room`, {
      token,
    });
  }

  actuators(token, deviceId) {
    return this.json(`v1/devices/${encodeURIComponent(deviceId)}/actuators`, {
      token,
    });
  }

  actuate(token, deviceId, actuatorId, command) {
    return this.json(
      `v1/devices/${encodeURIComponent(deviceId)}/actuators/${encodeURIComponent(actuatorId)}/actions`,
      { token, method: "POST", body: command, timeout: 30_000 },
    );
  }

  // -- voice ------------------------------------------------------------------

  /** Raw audio bytes → transcript (Edge whisper). */
  async transcribe(token, audio) {
    const data = await this.json("v1/edge/transcribe", {
      token,
      method: "POST",
      body: audio instanceof Blob ? audio : new Blob([audio]),
      timeout: 60_000,
    });
    return data.text || "";
  }

  /** Text → WAV bytes (Edge TTS). */
  async speak(token, text) {
    const response = await this.request("v1/edge/speak", {
      token,
      method: "POST",
      body: { text },
      timeout: 60_000,
    });
    return response.arrayBuffer();
  }
}

/** Parse the `\n\n`-delimited v2/messages frame stream. */
/**
 * Attachments are prepended to `text` wrapped in a sentinel envelope —
 * readable to the model, and `stripAttachments` removes them cleanly for
 * display/history replay.
 */
export function attachBlock(label, lines) {
  return `[attached: ${label}]\n${lines.join("\n")}\n[/attached]\n\n`;
}

export function stripAttachments(text) {
  return String(text || "")
    .replace(/\[attached:[^\]]*\][\s\S]*?\[\/attached\]\s*/g, "")
    .trim();
}

/**
 * Some edge models leak chat-ml scaffolding into `text`
 * (`<|start|>assistant<|channel|>final<|message|>…`). Content after the
 * last `<|message|>` marker is the user-facing reply; anything left is
 * stripped of `<|…|>` sequences.
 */
export function stripControlMarkers(text) {
  const s = String(text);
  if (!s.includes("<|"))
    // Degenerate leaks with no pipes at all: `assistantfinal>**Hi!**`,
    // `assistantfinal thoth-automation{…}`
    return s
      .replace(/^assistantfinal\s*answer(?![a-z])[>}\s]*/, "")
      .replace(/^assistantfinal(?![a-z])[>}\s]*/, "")
      .replace(/^[a-z|]*final[>}]/, "")
      .trim();
  // The model sometimes emits malformed tokens (`<|start|assistantfinal|}`),
  // so match permissively and keep only what follows the last message opener.
  const OPEN_RE = /<\|(?:message|start)\b[a-zA-Z|]*[>}]?/g;
  let m;
  let end = -1;
  while ((m = OPEN_RE.exec(s))) end = m.index + m[0].length;
  return (end >= 0 ? s.slice(end) : s)
    .replace(/<\|[a-zA-Z|]*[>}]?/g, "")
    .replace(/^assistant\s*final\s*answer(?=[>}\sA-Z"]|$)/i, "")
    .replace(/^assistant\s*final(?=[>}\sA-Z"]|$)/i, "")
    .replace(/^[>}\s]+/, "")
    .trim();
}

export function parseMessageStream(raw) {
  let answer = null;
  let failure = null;
  for (const frame of raw.split("\n\n")) {
    const line = frame.trim();
    if (!line) continue;
    const sep = line.indexOf(":");
    const kind = sep === -1 ? line : line.slice(0, sep);
    const payload = sep === -1 ? "" : line.slice(sep + 1).trim();
    if (kind === "done") {
      try {
        answer = JSON.parse(decodeBase64(payload));
      } catch {
        try {
          answer = JSON.parse(payload);
        } catch {
          /* keep looking */
        }
      }
    } else if (kind === "error") {
      try {
        failure = JSON.parse(payload);
      } catch {
        failure = { message: payload || "chat is unavailable" };
      }
    }
  }
  if (answer)
    return {
      id: answer.id,
      text: stripControlMarkers(answer.text || ""),
      sender: answer.sender || "ai",
    };
  if (failure)
    throw new EdgeBrainError(
      "unavailable",
      failure.message || "chat is unavailable",
    );
  throw new EdgeBrainError("unavailable", "Edge Brain returned no answer");
}

function decodeBase64(value) {
  if (typeof atob === "function") {
    const binary = atob(value);
    const bytes = Uint8Array.from(binary, (c) => c.charCodeAt(0));
    return new TextDecoder().decode(bytes);
  }
  return Buffer.from(value, "base64").toString("utf-8");
}
