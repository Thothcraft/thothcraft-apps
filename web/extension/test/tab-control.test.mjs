import { test } from "node:test";
import assert from "node:assert/strict";
import { automationTarget, parseGrants, updateGrants } from "../src/lib/tab-control.js";

test("a granted tab is controlled in place regardless of mode", () => {
  const grants = updateGrants(new Set(), 7, true);
  for (const mode of ["assist", "interactive", "autonomous"])
    assert.deepEqual(automationTarget({ mode, controlTabId: 7, grants }), { kind: "tab", tabId: 7 });
});

test("without a grant the execution mode decides", () => {
  const grants = parseGrants([3]);
  assert.equal(automationTarget({ mode: "assist", controlTabId: 7, grants }).kind, "advisory");
  assert.equal(automationTarget({ mode: "interactive", controlTabId: 7, grants }).kind, "own-tab");
  assert.equal(automationTarget({ mode: "autonomous", grants }).kind, "delegate");
});

test("revoking and malformed storage never grant", () => {
  const grants = updateGrants(parseGrants([7, "8", null]), 7, false);
  assert.equal(grants.size, 0);
  assert.equal(updateGrants(grants, "9", true).size, 0);
});
