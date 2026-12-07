/**
 * Settings, session token cache, observation spool and local analytics —
 * all backed by chrome.storage.local with an in-memory fallback so the
 * same modules run under Node tests.
 */

const memory = new Map();

function area() {
  return (
    globalThis.chrome?.storage?.local ?? {
      get: async (keys) => {
        const out = {};
        const list = Array.isArray(keys)
          ? keys
          : keys === null
            ? [...memory.keys()]
            : [keys];
        for (const k of list) if (memory.has(k)) out[k] = memory.get(k);
        return out;
      },
      set: async (items) => {
        for (const [k, v] of Object.entries(items)) memory.set(k, v);
      },
      remove: async (keys) => {
        for (const k of [].concat(keys)) memory.delete(k);
      },
    }
  );
}

export const DEFAULT_SETTINGS = {
  // --- connectivity (route priority: daemon → direct → relay → offline) ---
  endpoint: "http://localhost:8000",
  cloudEndpoint: "https://api.thothcraft.com",
  brainDeviceId: "",
  connectionDaemon: true,
  // --- edge-local credentials (direct route) ---
  accessKey: "",
  timelineKey: "",
  deviceName: "chrome",
  // --- registered browser device identity (cloud registry) ---
  browserDeviceId: "",
  // --- digital sensing (granularity per spec: each class opt-in) ---
  sensing: true,
  senseDomains: true,
  senseTitles: true,
  senseDuration: true,
  senseTabs: true,
  recordTitles: true,
  domainAllowlist: "",
  domainBlocklist: "",
  capturePageContent: false,
  // --- features ---
  notifications: true,
  voice: true,
  autoAttachPage: true,
  attachTabs: false,
  attachMemory: true,
  automationApproval: true,
  automationMode: "assist", // assist | interactive | autonomous
  cloudFallback: true,
  model: "auto",
};

export async function getSettings() {
  const { settings } = await area().get("settings");
  return { ...DEFAULT_SETTINGS, ...(settings || {}) };
}

export async function saveSettings(patch) {
  const settings = { ...(await getSettings()), ...patch };
  await area().set({ settings });
  return settings;
}

export function allowlistOf(settings) {
  return (settings.domainAllowlist || "")
    .split(/[\s,]+/)
    .map((d) => d.trim().toLowerCase())
    .filter(Boolean);
}

// -- session token --------------------------------------------------------

export async function getSession() {
  const { session } = await area().get("session");
  if (!session?.token) return null;
  if (session.expires && session.expires < Date.now() + 60_000) return null;
  return session.token;
}

export async function putSession(token, ttlMs = 11 * 3600 * 1000) {
  await area().set({ session: { token, expires: Date.now() + ttlMs } });
}

export async function clearSession() {
  await area().remove("session");
}

// -- observation spool ----------------------------------------------------
// Pending digital-activity observations survive service-worker restarts and
// Edge Brain outages, exactly like the macOS collector's pending/ spool.

const SPOOL_KEY = "spool";
const SPOOL_MAX = 500;

export async function spoolPush(observations) {
  const { [SPOOL_KEY]: spool = [] } = await area().get(SPOOL_KEY);
  const merged = [...spool, ...observations].slice(-SPOOL_MAX);
  await area().set({ [SPOOL_KEY]: merged });
  return merged.length;
}

export async function spoolDrain() {
  const { [SPOOL_KEY]: spool = [] } = await area().get(SPOOL_KEY);
  return spool;
}

export async function spoolClear(count) {
  const { [SPOOL_KEY]: spool = [] } = await area().get(SPOOL_KEY);
  await area().set({ [SPOOL_KEY]: spool.slice(count) });
}

// -- productivity analytics -------------------------------------------------
// Local per-day rollup of seconds per category. Local-first: the same data
// reaches Edge Brain as observations; the local copy powers instant charts.

const ANALYTICS_PREFIX = "analytics:";
const ANALYTICS_KEEP_DAYS = 31;

function dayKey(stamp = Date.now()) {
  return `${ANALYTICS_PREFIX}${new Date(stamp).toISOString().slice(0, 10)}`;
}

export async function recordAnalytics(category, seconds) {
  if (!seconds) return;
  const key = dayKey();
  const { [key]: day = {} } = await area().get(key);
  day[category] = (day[category] || 0) + seconds;
  await area().set({ [key]: day });
  // Prune old days.
  const all = await area().get(null);
  const stale = Object.keys(all)
    .filter((k) => k.startsWith(ANALYTICS_PREFIX))
    .sort()
    .slice(0, -ANALYTICS_KEEP_DAYS);
  if (stale.length) await area().remove(stale);
}

export async function analyticsDays(n = 7) {
  const all = await area().get(null);
  const days = {};
  for (const [key, value] of Object.entries(all)) {
    if (key.startsWith(ANALYTICS_PREFIX))
      days[key.slice(ANALYTICS_PREFIX.length)] = value;
  }
  return Object.fromEntries(Object.entries(days).sort().slice(-n));
}

// -- misc state -------------------------------------------------------------

export async function getState(key) {
  const { state = {} } = await area().get("state");
  return state[key];
}

export async function setState(key, value) {
  const { state = {} } = await area().get("state");
  state[key] = value;
  await area().set({ state });
}
