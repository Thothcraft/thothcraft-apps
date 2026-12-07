import test from "node:test";
import assert from "node:assert/strict";
import {
  EdgeBrainClient,
  EdgeBrainError,
  normalizeEndpoint,
  parseMessageStream,
} from "../src/lib/edge-client.js";

test("endpoint policy: https ok, http loopback ok, everything else rejected", () => {
  assert.equal(
    normalizeEndpoint("https://edge.thothcraft.com/"),
    "https://edge.thothcraft.com",
  );
  assert.equal(
    normalizeEndpoint("http://localhost:8000"),
    "http://localhost:8000",
  );
  assert.equal(
    normalizeEndpoint("http://127.0.0.1:8000/api"),
    "http://127.0.0.1:8000",
  );
  assert.throws(
    () => normalizeEndpoint("http://edge.example.com"),
    /https:\/\/host|http:\/\/localhost/,
  );
  assert.throws(
    () => normalizeEndpoint("https://user:pass@edge.com"),
    EdgeBrainError,
  );
  assert.throws(() => normalizeEndpoint("ftp://x"), EdgeBrainError);
  assert.throws(() => normalizeEndpoint(""), EdgeBrainError);
});

function responder(status, body, headers = {}) {
  return async () =>
    new Response(typeof body === "string" ? body : JSON.stringify(body), {
      status,
      headers: { "Content-Type": "application/json", ...headers },
    });
}

test("session exchanges the access key for a bearer token", async () => {
  let seen;
  const fetchImpl = async (url, init) => {
    seen = { url, init };
    return new Response(
      JSON.stringify({ access_token: "tok-1", token_type: "bearer" }),
      { status: 200 },
    );
  };
  const client = new EdgeBrainClient("http://127.0.0.1:8000", { fetchImpl });
  assert.equal(await client.session("the-key"), "tok-1");
  assert.equal(seen.url, "http://127.0.0.1:8000/v1/edge/session");
  assert.equal(JSON.parse(seen.init.body).secret, "the-key");
});

test("ingestObservations uses X-Timeline-Key when provided", async () => {
  let seen;
  const client = new EdgeBrainClient("http://localhost:8000", {
    fetchImpl: async (url, init) => {
      seen = init;
      return new Response('{"stored":1,"duplicates":0}');
    },
  });
  const out = await client.ingestObservations(
    { timelineKey: "key-32-chars-long-aaaaaaaaaaaaaaaaaa" },
    [
      {
        id: "x",
        ts: "2026-01-01T00:00:00Z",
        kind: "digital",
        device: "chrome",
        label: "github.com",
      },
    ],
  );
  assert.equal(out.stored, 1);
  assert.equal(seen.headers["X-Timeline-Key"].startsWith("key-32"), true);
  assert.equal(seen.headers.Authorization, undefined);
});

test("401 surfaces as a credentials error", async () => {
  const client = new EdgeBrainClient("http://localhost:8000", {
    fetchImpl: responder(401, {}),
  });
  await assert.rejects(
    client.timeline("tok"),
    (err) => err.kind === "credentials",
  );
});

test("parseMessageStream decodes the base64 done frame", () => {
  const wire = { id: "m1", sender: "ai", text: "hello there" };
  const raw = `think: waiting\n\ndone: ${Buffer.from(JSON.stringify(wire)).toString("base64")}\n\n`;
  assert.deepEqual(parseMessageStream(raw), {
    id: "m1",
    text: "hello there",
    sender: "ai",
  });
});

test("parseMessageStream strips chat-ml control markers", () => {
  const leaky =
    "We need to respond. <|end|><|start|>assistant<|channel|>final<|message|>" +
    "I don't have evidence of the page content.";
  const wire = { id: "m2", sender: "ai", text: leaky };
  const raw = `done: ${Buffer.from(JSON.stringify(wire)).toString("base64")}\n\n`;
  assert.equal(
    parseMessageStream(raw).text,
    "I don't have evidence of the page content.",
  );
});

test("parseMessageStream strips malformed control markers", () => {
  const leaky =
    "We need to answer concisely. Provide answer accordingly." +
    "<|start|assistantfinal|}We're on the main Chrome Web Store page.";
  const wire = { id: "m3", sender: "ai", text: leaky };
  const raw = `done: ${Buffer.from(JSON.stringify(wire)).toString("base64")}\n\n`;
  assert.equal(
    parseMessageStream(raw).text,
    "We're on the main Chrome Web Store page.",
  );
});

test("parseMessageStream strips pipe-less marker leaks", () => {
  const wire = { id: "m4", sender: "ai", text: "assistantfinal>**Hi!**" };
  const raw = `done: ${Buffer.from(JSON.stringify(wire)).toString("base64")}\n\n`;
  assert.equal(parseMessageStream(raw).text, "**Hi!**");
});

test("parseMessageStream surfaces error frames", () => {
  assert.throws(
    () =>
      parseMessageStream('error: {"message":"busy","error":"unavailable"}\n\n'),
    (err) => err.kind === "unavailable" && /busy/.test(err.message),
  );
  assert.throws(() => parseMessageStream("garbage"), EdgeBrainError);
});

test("sendMessage posts text and parses the reply", async () => {
  let seenBody;
  const wire = { id: "m2", sender: "ai", text: "answer" };
  const client = new EdgeBrainClient("http://localhost:8000", {
    fetchImpl: async (url, init) => {
      assert.match(url, /chat_session_id=browser/);
      seenBody = JSON.parse(init.body);
      return new Response(
        `done: ${Buffer.from(JSON.stringify(wire)).toString("base64")}\n\n`,
        { status: 200 },
      );
    },
  });
  const reply = await client.sendMessage("tok", {
    text: "hi",
    fileIds: ["f1"],
  });
  assert.equal(reply.text, "answer");
  assert.equal(seenBody.text, "hi");
  assert.deepEqual(seenBody.file_ids, ["f1"]);
});
