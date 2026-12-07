import test from "node:test";
import assert from "node:assert/strict";
import { ActivityTracker, toWireObservation } from "../src/lib/tracker.js";

const tab = (id, url, title) => ({ id, url, title });

function make(now) {
  return new ActivityTracker({ device: "chrome", now });
}

test("focus→focus closes the first segment with duration", () => {
  let t = 1_000_000;
  const tracker = make(() => t);
  assert.equal(tracker.focus(tab(1, "https://github.com/x", "repo")), null);
  t += 65_000;
  const seg = tracker.focus(tab(2, "https://arxiv.org/p", "paper"));
  assert.match(seg.detail, /github\.com/);
  assert.equal(seg.duration_s, 65);
  assert.equal(seg.kind, "digital");
  assert.equal(seg.category, "development");
  assert.match(seg.label, /github\.com — repo/);
  assert.match(seg.id, /^chrome:chrome:\d+:github\.com$/);
});

test("idle closes the open segment", () => {
  let t = 0;
  const tracker = make(() => t);
  tracker.focus(tab(1, "https://youtube.com/v", "video"));
  t = 30_000;
  const seg = tracker.idle();
  assert.equal(seg.category, "entertainment");
  assert.equal(tracker.idle(), null); // nothing open anymore
});

test("non-http tabs are ignored", () => {
  const tracker = make(() => 0);
  assert.equal(tracker.focus(tab(1, "chrome://extensions", "")), null);
  assert.equal(tracker.active, null);
});

test("allowlist restricts sensing to listed domains (subdomains included)", () => {
  let t = 0;
  const tracker = new ActivityTracker({
    allowlist: ["github.com"],
    now: () => t,
  });
  tracker.focus(tab(1, "https://reddit.com/x", "r")); // not allowed — nothing opens
  assert.equal(tracker.active, null);
  tracker.focus(tab(2, "https://gist.github.com/a", "gist"));
  assert.equal(tracker.active.domain, "gist.github.com");
});

test("recordTitles=false records domain only", () => {
  let t = 0;
  const tracker = new ActivityTracker({ recordTitles: false, now: () => t });
  tracker.focus(tab(1, "https://github.com/x", "secret title"));
  t = 10_000;
  const seg = tracker.flush();
  assert.equal(seg.label, "github.com");
});

test("toWireObservation strips the local-only category", () => {
  const wire = toWireObservation({ category: "research", id: "a", label: "l" });
  assert.equal(wire.category, undefined);
  assert.equal(wire.id, "a");
});

test("navigation within a tab produces a new segment", () => {
  let t = 0;
  const tracker = make(() => t);
  tracker.focus(tab(1, "https://a.com", "A"));
  t = 5_000;
  const seg = tracker.update(tab(1, "https://b.com", "B"));
  assert.match(seg.detail, /a\.com/);
  assert.equal(tracker.active.domain, "b.com");
});
