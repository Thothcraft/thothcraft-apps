/**
 * "Allow control of this tab" — an explicit, per-tab grant from the side panel.
 * A granted tab runs approved plans in place; without a grant the configured
 * execution mode applies (assist: advisory, interactive: a separate tab,
 * autonomous: delegated to the Edge Brain). Grants never outlive their tab.
 */

export function parseGrants(stored) {
  return new Set(Array.isArray(stored) ? stored.filter(Number.isInteger) : []);
}

export function updateGrants(grants, tabId, allow) {
  const next = new Set(grants);
  if (!Number.isInteger(tabId)) return next;
  if (allow) next.add(tabId);
  else next.delete(tabId);
  return next;
}

export function automationTarget({ mode = "assist", controlTabId = null, grants = new Set() }) {
  if (Number.isInteger(controlTabId) && grants.has(controlTabId))
    return { kind: "tab", tabId: controlTabId };
  if (mode === "autonomous") return { kind: "delegate" };
  if (mode === "interactive") return { kind: "own-tab" };
  return { kind: "advisory" };
}
