/**
 * Mock Edge Brain — implements the endpoints the extension calls, with the
 * same wire shapes as server/edge.py + server/v1/*.
 */

import http from "node:http";

const ACCESS_KEY = "test-edge-key-thirty-two-characters!";
const TOKEN = "test-session-token";

export function startMockBrain() {
  const received = {
    observations: [],
    messages: [],
    memories: [],
    files: [],
    activity: [],
    tasks: [],
  };

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://x");
    const body =
      req.method === "GET" || req.method === "HEAD"
        ? null
        : JSON.parse((await readBody(req)) || "{}");
    const authed = req.headers.authorization === `Bearer ${TOKEN}`;
    const ingestOk = req.headers["x-timeline-key"] === ACCESS_KEY || authed;

    const send = (code, data, type = "application/json") => {
      res.writeHead(code, { "Content-Type": type });
      res.end(type === "application/json" ? JSON.stringify(data) : data);
    };

    if (url.pathname === "/v1/thoth/companion" && req.method === "POST") {
      if (!authed) return send(401, { detail: "Missing owner token" });
      return send(200, { action: body.action });
    }

    if (url.pathname === "/v1/health")
      return send(200, { status: "ok", profile: "edge" });

    if (url.pathname === "/v1/edge/session") {
      if (body?.secret === ACCESS_KEY)
        return send(200, { access_token: TOKEN, token_type: "bearer" });
      return send(401, { detail: "Invalid local access key" });
    }

    if (
      url.pathname === "/v1/local/timeline/observations" &&
      req.method === "POST"
    ) {
      if (!ingestOk)
        return send(401, { detail: "Invalid timeline collector credential" });
      const obs = body.observations || [];
      const before = received.observations.length;
      const seen = new Set(
        received.observations.map((o) => `${o.device}:${o.id}`),
      );
      for (const o of obs)
        if (!seen.has(`${o.device}:${o.id}`)) received.observations.push(o);
      return send(200, {
        stored: received.observations.length - before,
        duplicates: obs.length - (received.observations.length - before),
      });
    }

    if (url.pathname === "/v1/local/timeline" && req.method === "GET") {
      if (!authed) return send(401, {});
      return send(200, {
        minutes: received.observations.map((o) => ({
          minute: o.ts,
          status: "observed",
          observation_count: 1,
          observations: [o],
        })),
        reports: [],
        truncated: false,
      });
    }

    if (url.pathname === "/v2/messages" && req.method === "POST") {
      if (!authed) return send(401, {});
      received.messages.push(body);
      const wire = {
        id: "m-1",
        created_at: new Date().toISOString(),
        text: `Brain: ${body.text}`,
        sender: "ai",
        type: "text",
      };
      return send(
        200,
        `done: ${Buffer.from(JSON.stringify(wire)).toString("base64")}\n\n`,
        "text/plain",
      );
    }

    if (url.pathname === "/v2/messages" && req.method === "GET") {
      if (!authed) return send(401, {});
      return send(200, []);
    }

    if (url.pathname === "/v3/memories" && req.method === "POST") {
      if (!authed) return send(401, {});
      received.memories.push(body);
      return send(201, { id: `mem-${received.memories.length}`, ...body });
    }

    if (url.pathname === "/v3/memories") {
      if (!authed) return send(401, {});
      return send(200, { memories: received.memories });
    }

    if (url.pathname === "/v1/local-tasks/run") {
      if (!authed) return send(401, {});
      received.tasks.push(body);
      return send(200, {
        filename: "result.md",
        content: `# Result\nTask: ${body.prompt}`,
        model: "mock",
      });
    }

    if (url.pathname === "/v1/rooms") {
      if (!authed) return send(401, {});
      return send(200, {
        rooms: [
          {
            device_id: "room1",
            device_name: "Room 1",
            online: true,
            room: { name: "Room 1", occupancy: "occupied", devices: [] },
          },
        ],
      });
    }

    if (url.pathname === "/v1/devices") {
      if (!authed) return send(401, {});
      return send(200, { devices: [], count: 0 });
    }

    // Cloud Brain relay — POST /v1/nodes/{id}/api {method,path,body} loops the
    // forwarded request back through this server's route table (as the real
    // relay does down the node's WSS tunnel).
    const relayMatch = url.pathname.match(/^\/v1\/nodes\/([^/]+)\/api$/);
    if (relayMatch && req.method === "POST") {
      if (!req.headers.authorization?.startsWith("Bearer "))
        return send(401, { detail: "missing bearer token" });
      if (relayMatch[1] === "offline-node")
        return send(503, { detail: "node offline" });
      const { method = "GET", path, body: inner } = body || {};
      const relayed = await new Promise((resolve, reject) => {
        const innerReq = http.request(
          {
            host: "127.0.0.1",
            port: server.address().port,
            method,
            path,
            headers: {
              "content-type": "application/json",
              authorization: `Bearer ${TOKEN}`,
            },
          },
          (r) => {
            let d = "";
            r.on("data", (c) => (d += c));
            r.on("end", () => {
              try {
                resolve(JSON.parse(d || "null"));
              } catch {
                resolve(d);
              }
            });
          },
        );
        innerReq.on("error", reject);
        innerReq.end(inner ? JSON.stringify(inner) : null);
      });
      return send(200, relayed);
    }

    if (url.pathname === "/api/device/list") {
      if (!req.headers.authorization?.startsWith("Bearer "))
        return send(401, {});
      return send(200, {
        devices: [
          {
            device_id: "brain-1",
            device_name: "Kitchen Brain",
            device_type: "edge_brain",
            online: true,
          },
        ],
      });
    }

    send(404, { detail: `no mock route ${req.method} ${url.pathname}` });
  });

  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      resolve({
        server,
        received,
        port: server.address().port,
        url: `http://127.0.0.1:${server.address().port}`,
        ACCESS_KEY,
      });
    });
  });
}

function readBody(req) {
  return new Promise((resolve) => {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf-8")));
  });
}
