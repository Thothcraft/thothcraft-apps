import test from "node:test";
import assert from "node:assert/strict";
import {
  extractAutomation,
  validatePlan,
  describePlan,
} from "../src/lib/automation.js";

const good = {
  name: "Search workflow",
  steps: [
    { op: "goto", url: "https://example.com" },
    { op: "type", selector: "#q", value: "thoth" },
    { op: "press", key: "Enter" },
    { op: "extract", selector: ".result" },
  ],
};

test("extracts a fenced thoth-automation block", () => {
  const reply = `Here is the plan.\n\n\`\`\`thoth-automation\n${JSON.stringify(good)}\n\`\`\`\nDone.`;
  const result = extractAutomation(reply);
  assert.equal(result.ok, true);
  assert.equal(result.plan.name, "Search workflow");
  assert.equal(result.plan.steps.length, 4);
});

test("extracts a bare automation JSON object", () => {
  const reply = `Try this: {"automation": ${JSON.stringify(good)}}`;
  assert.equal(extractAutomation(reply).ok, true);
});

test("rejects invalid plans", () => {
  assert.equal(validatePlan({ steps: [] }).ok, false);
  assert.match(
    validatePlan({ steps: [{ op: "goto", url: "javascript:alert(1)" }] })
      .reason,
    /http/,
  );
  assert.match(validatePlan({ steps: [{ op: "nuke" }] }).reason, /unknown op/);
  assert.match(
    validatePlan({ steps: [{ op: "wait", ms: 60_000 }] }).reason,
    /wait/,
  );
  assert.equal(
    validatePlan({ steps: Array(30).fill({ op: "shot" }) }).ok,
    false,
  );
  assert.equal(
    validatePlan({ steps: [{ op: "click", selector: "a".repeat(600) }] }).ok,
    false,
  );
});

test("no automation in plain text returns null", () => {
  assert.equal(extractAutomation("just a normal answer"), null);
});

test("describePlan renders readable steps", () => {
  const lines = describePlan(validatePlan(good).plan);
  assert.match(lines[0], /1\. open https:\/\/example\.com/);
  assert.match(lines[2], /3\. press Enter/);
});

test("accepts the model's common schema variants", () => {
  const aliased = extractAutomation(
    '```thoth-automation\n{"actions":[{"action":"open_url","url":"https://a.io"},{"action":"fill","selector":"#u","text":"bob"},{"action":"keypress","key":"Enter"},{"action":"screenshot"}]}\n```',
  );
  assert.equal(aliased.ok, true, aliased.reason);
  const ops = aliased.plan.steps.map((s) => s.op);
  assert.deepEqual(ops, ["goto", "type", "press", "shot"]);
  assert.equal(aliased.plan.steps[1].value, "bob");

  const seconds = validatePlan({
    steps: [{ op: "wait", seconds: 2 }],
  });
  assert.equal(seconds.ok, true, seconds.reason);
  assert.equal(seconds.plan.steps[0].ms, 2000);
});

test("extracts a fence-less thoth-automation label", () => {
  const r = extractAutomation(
    'assistantfinal thoth-automation{"steps":[{"op":"goto","url":"https://a.io"}]}',
  );
  assert.equal(r.ok, true, r.reason);
  assert.equal(r.plan.steps[0].op, "goto");
});

test("extracts a bare steps object with no label", () => {
  const r = extractAutomation(
    'Sure — here is the plan:\n{"steps":[{"op":"click","selector":"#go"}]}',
  );
  assert.equal(r.ok, true, r.reason);
});
