/**
 * Minimal chrome.* stub for Node tests. Registers listeners so tests can
 * fire synthetic events through the service worker's real wiring.
 */

export function installChromeStub() {
  const listeners = new Map();
  const storage = new Map();
  const calls = [];

  const event = (name) => {
    const api = {
      addListener: (fn) => listeners.set(name, fn),
      fire: (...args) => listeners.get(name)?.(...args),
      has: () => listeners.has(name),
    };
    return api;
  };

  const chrome = {
    runtime: {
      onInstalled: event("onInstalled"),
      onStartup: event("onStartup"),
      onMessage: event("onMessage"),
      onCommand: event("onCommand"),
      sendMessage: async () => {},
      getURL: (p) => `chrome-extension://stub/${p}`,
      openOptionsPage: () => calls.push(["openOptionsPage"]),
    },
    sidePanel: {
      setPanelBehavior: async (b) => calls.push(["setPanelBehavior", b]),
      open: async (o) => calls.push(["sidePanel.open", o]),
    },
    contextMenus: {
      create: (m) => calls.push(["contextMenus.create", m]),
      removeAll: (cb) => {
        calls.push(["contextMenus.removeAll"]);
        cb?.();
      },
      onClicked: event("contextMenus.onClicked"),
    },
    idle: {
      setDetectionInterval: (s) => calls.push(["idle.setDetectionInterval", s]),
      onStateChanged: event("idle.onStateChanged"),
    },
    alarms: {
      create: (name, spec) => {
        const i = calls.findIndex((c) => c[0] === "alarms.create" && c[1] === name);
        if (i >= 0) calls[i] = ["alarms.create", name, spec];
        else calls.push(["alarms.create", name, spec]);
      },
      onAlarm: event("alarms.onAlarm"),
    },
    tabs: {
      _tabs: new Map(),
      _active: null,
      _seq: 1,
      query: async (q) => {
        const all = [...chrome.tabs._tabs.values()];
        return q.active ? all.filter((t) => t.id === chrome.tabs._active) : all;
      },
      get: async (id) => chrome.tabs._tabs.get(id),
      create: async ({ url, active }) => {
        const id = chrome.tabs._seq++;
        const tab = {
          id,
          url: url || "about:blank",
          title: "",
          status: "loading",
          active: Boolean(active),
        };
        chrome.tabs._tabs.set(id, tab);
        return tab;
      },
      update: async (id, { url }) => {
        const tab = chrome.tabs._tabs.get(id);
        tab.url = url;
        tab.status = "complete";
        return tab;
      },
      onActivated: event("tabs.onActivated"),
      onUpdated: event("tabs.onUpdated"),
      onRemoved: event("tabs.onRemoved"),
      captureVisibleTab: async () => "data:image/png;base64,AAAA",
    },
    windows: {
      WINDOW_ID_NONE: -1,
      onFocusChanged: event("windows.onFocusChanged"),
    },
    downloads: {
      onChanged: event("downloads.onChanged"),
      search: async () => [],
    },
    notifications: {
      create: async (id, opts) =>
        calls.push(["notifications.create", id, opts]),
    },
    action: {
      setBadgeText: async (o) => calls.push(["action.setBadgeText", o]),
      setBadgeBackgroundColor: async (o) =>
        calls.push(["action.setBadgeBackgroundColor", o]),
    },
    scripting: {
      executeScript: async ({ func, args = [] }) => [{ result: func(...args) }],
    },
    commands: { onCommand: event("commands.onCommand") },
    storage: {
      session: (() => {
        const area = new Map();
        return {
          get: async (key) => (area.has(key) ? { [key]: area.get(key) } : {}),
          set: async (items) => {
            for (const [k, v] of Object.entries(items)) area.set(k, v);
          },
        };
      })(),
      local: {
        get: async (keys) => {
          if (keys === null || keys === undefined)
            return Object.fromEntries(storage);
          const list = Array.isArray(keys) ? keys : [keys];
          const out = {};
          for (const k of list) if (storage.has(k)) out[k] = storage.get(k);
          return out;
        },
        set: async (items) => {
          for (const [k, v] of Object.entries(items)) storage.set(k, v);
        },
        remove: async (keys) => {
          for (const k of [].concat(keys)) storage.delete(k);
        },
      },
    },
    // test helpers
    _listeners: listeners,
    _storage: storage,
    _calls: calls,
    // drive a synthetic tab to the foreground and complete a load
    openTab: async (url, title = "") => {
      // Real browsing spends wall-clock time on a page; let timestamps advance.
      await new Promise((r) => setTimeout(r, 5));
      const tab = await chrome.tabs.create({ url, active: true });
      tab.title = title;
      tab.status = "complete";
      chrome.tabs._active = tab.id;
      await listeners.get("tabs.onActivated")?.({ tabId: tab.id, windowId: 1 });
      await listeners.get("tabs.onUpdated")?.(
        tab.id,
        { status: "complete" },
        tab,
      );
      return tab;
    },
    sendToBackground: (message) =>
      new Promise((resolve) =>
        listeners.get("onMessage")?.(message, {}, resolve),
      ),
  };

  globalThis.chrome = chrome;
  return chrome;
}
