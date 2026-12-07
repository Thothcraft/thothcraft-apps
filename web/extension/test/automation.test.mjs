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
