/**
 * Browser automation DSL for authorized Edge Brain agents.
 *
 * An agent reply (or a delegated task result) may carry a fenced
 * ```thoth-automation block holding a JSON workflow. The sidebar renders
 * it for explicit user approval before any step executes — parsing and
 * validation live here so the executor only ever sees a checked plan.
 *
 * Step ops:
 *   goto    {url}                        — navigate the automation tab
 *   click   {selector}                   — click an element
 *   type    {selector, value, clear?}    — fill a field
 *   press   {selector?, key}             — send a key (Enter, Tab…)
 *   scroll  {x?, y?} | {selector}        — scroll the page or to an element
 *   extract {selector?, attr?}           — read text/attr (bounded)
 *   wait    {ms} | {selector, timeout?}  — pause or wait for an element
 *   shot    {}                           — capture the visible tab
 */

const MAX_STEPS = 24;
const MAX_SELECTOR = 500;
const MAX_VALUE = 8_000;
const MAX_URL = 2_000;

const OPS = new Set([
  "goto",
  "click",
  "type",
  "press",
  "scroll",
  "extract",
  "wait",
  "shot",
]);

function bad(reason) {
  return { ok: false, reason };
}

// Local models often paraphrase the DSL (`actions`/`action:"open_url"`).
// Translate the common variants into our canonical {steps:[{op:…}]} shape.
const OP_ALIASES = {
  goto: "goto",
  open_url: "goto",
  navigate: "goto",
  go_to: "goto",
  visit: "goto",
  click: "click",
  tap: "click",
  type: "type",
  fill: "type",
  input: "type",
  enter_text: "type",
  press: "press",
  keypress: "press",
  scroll: "scroll",
  scroll_to: "scroll",
  extract: "extract",
  read: "extract",
  get_text: "extract",
  scrape: "extract",
  wait: "wait",
  sleep: "wait",
  delay: "wait",
  wait_for: "wait",
  shot: "shot",
  screenshot: "shot",
};

function normalizeStep(step) {
  if (!step || typeof step !== "object") return step;
  const op = OP_ALIASES[String(step.op ?? step.action ?? step.type ?? "")];
  if (!op) return step;
  const out = { ...step, op };
  if (step.value === undefined && typeof step.text === "string")
    out.value = step.text;
  if (step.url === undefined && typeof step.href === "string")
    out.url = step.href;
  if (step.ms === undefined && typeof step.seconds === "number")
    out.ms = step.seconds * 1000;
  if (step.ms === undefined && typeof step.duration === "number")
    out.ms = step.duration;
  return out;
}

function normalizePlan(doc) {
  if (!doc || typeof doc !== "object") return doc;
  const steps = Array.isArray(doc.steps)
    ? doc.steps
    : Array.isArray(doc.actions)
      ? doc.actions
      : null;
  if (!steps) return doc;
  return { name: doc.name, steps: steps.map(normalizeStep) };
}

function validSelector(value) {
  return (
    typeof value === "string" &&
    value.length > 0 &&
    value.length <= MAX_SELECTOR
  );
}

function validUrl(value) {
  if (typeof value !== "string" || value.length === 0 || value.length > MAX_URL)
    return false;
  try {
    const url = new URL(value);
    return url.protocol === "https:" || url.protocol === "http:";
  } catch {
    return false;
  }
}

export function validateStep(step) {
  if (!step || typeof step !== "object" || !OPS.has(step.op)) {
    return `unknown op ${step?.op ?? "(missing)"}`;
  }
  switch (step.op) {
    case "goto":
      return validUrl(step.url) ? null : "goto needs an http(s) url";
    case "click":
      return validSelector(step.selector) ? null : "click needs a selector";
    case "type":
      if (!validSelector(step.selector)) return "type needs a selector";
      if (typeof step.value !== "string" || step.value.length > MAX_VALUE)
        return "type needs a value";
      return null;
    case "press":
      if (step.selector !== undefined && !validSelector(step.selector))
        return "press: bad selector";
      return typeof step.key === "string" && step.key.length <= 32
        ? null
        : "press needs a key";
    case "scroll":
      if (step.selector !== undefined && !validSelector(step.selector))
        return "scroll: bad selector";
      return null;
    case "extract":
      if (step.selector !== undefined && !validSelector(step.selector))
        return "extract: bad selector";
      return null;
    case "wait": {
      const hasMs =
        typeof step.ms === "number" && step.ms >= 0 && step.ms <= 30_000;
      const hasSelector = validSelector(step.selector);
      return hasMs || hasSelector
        ? null
        : "wait needs ms (<=30s) or a selector";
    }
    case "shot":
      return null;
    default:
      return `unknown op ${step.op}`;
  }
}

/** Validate a parsed workflow object -> {ok, plan|reason}. */
export function validatePlan(doc) {
  doc = normalizePlan(doc);
  if (
    !doc ||
    typeof doc !== "object" ||
    !Array.isArray(doc.steps) ||
    doc.steps.length === 0
  ) {
    return bad("workflow has no steps");
  }
  if (doc.steps.length > MAX_STEPS)
    return bad(`workflow exceeds ${MAX_STEPS} steps`);
  for (let i = 0; i < doc.steps.length; i++) {
    const reason = validateStep(doc.steps[i]);
    if (reason) return bad(`step ${i + 1}: ${reason}`);
  }
  return {
    ok: true,
    plan: {
      name:
        typeof doc.name === "string"
          ? doc.name.slice(0, 120)
          : "Untitled workflow",
      steps: doc.steps,
    },
  };
}

/**
 * Pull the first ```thoth-automation fence (or a bare {"automation":...} JSON
 * object) out of agent text and validate it.
 */
export function extractAutomation(text) {
  if (typeof text !== "string") return null;
  const fence = /```(?:thoth-automation|automation)\s*\n([\s\S]*?)```/.exec(
    text,
  );
  let candidate = fence?.[1]?.trim();
  if (!candidate) {
    // Model sometimes drops the backticks: `thoth-automation{"steps":…}` or
    // a bare {"automation":…} object. Brace-match from the opener either way.
    const labeled = /(?:thoth-)?automation\b[^\n"{}]{0,20}({)/.exec(text);
    const keyed = text.indexOf('"automation"');
    let start = labeled
      ? labeled.index + labeled[0].length - 1
      : keyed === -1
        ? -1
        : text.lastIndexOf("{", keyed);
    if (start === -1) {
      // Bare plan object: {"steps":[…]} / {"actions":[…]} with no label.
      const bare = /"(?:steps|actions)"\s*:/.exec(text);
      if (!bare) return null;
      start = text.lastIndexOf("{", bare.index);
    }
    if (start === -1) return null;
    const end = findMatchingBrace(text, start);
    if (end === -1) return null;
    candidate = text.slice(start, end + 1);
  }
  let doc;
  try {
    doc = JSON.parse(candidate);
  } catch {
    return { ok: false, reason: "automation block is not valid JSON" };
  }
  return validatePlan(doc.automation ?? doc);
}

function findMatchingBrace(text, start) {
  if (start < 0 || text[start] !== "{") return -1;
  let depth = 0;
  let inString = false;
  let escape = false;
  for (let i = start; i < text.length; i++) {
    const c = text[i];
    if (escape) {
      escape = false;
      continue;
    }
    if (c === "\\" && inString) {
      escape = true;
      continue;
    }
    if (c === '"') {
      inString = !inString;
      continue;
    }
    if (inString) continue;
    if (c === "{") depth++;
    else if (c === "}" && --depth === 0) return i;
  }
  return -1;
}

/** Render a plan to the summary the approval card shows. */
export function describePlan(plan) {
  return plan.steps.map((step, i) => {
    const n = `${i + 1}.`;
    switch (step.op) {
      case "goto":
        return `${n} open ${step.url}`;
      case "click":
        return `${n} click ${step.selector}`;
      case "type":
        return `${n} type "${step.value.slice(0, 60)}" into ${step.selector}`;
      case "press":
        return `${n} press ${step.key}${step.selector ? ` on ${step.selector}` : ""}`;
      case "scroll":
        return `${n} scroll${step.selector ? ` to ${step.selector}` : ""}`;
      case "extract":
        return `${n} read ${step.selector || "page"}`;
      case "wait":
        return `${n} wait ${step.ms ? `${step.ms} ms` : `for ${step.selector}`}`;
      case "shot":
        return `${n} screenshot`;
      default:
        return `${n} ${step.op}`;
    }
  });
}
