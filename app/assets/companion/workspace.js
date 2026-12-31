// One locally bundled, token-free workspace for the four Edge clients.
(() => {
  const icons = {
    timeline: "M3 7h4m4 0h10M3 12h10m4 0h4M3 17h6m4 0h8",
    tasks: "m3 6 2 2 3-4m3 2h10M3 12l2 2 3-4m3 2h10M3 18l2 2 3-4m3 2h10",
    pc: "M3 4h18v13H3zM8 21h8m-4-4v4",
    devices: "M12 16H3V4h15v4M5 20h6M15 10h6v11h-6z",
    phone: "M6 2h12v20H6zM11 18h2",
    chrome:
      "M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0M16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0M12 8h9M8.6 14 4 6m12 8-5 8",
    practice: "m12 3 10 5-10 5L2 8zM6 11v6q6 5 12 0v-6M22 8v8",
    moon: "M21 14A9 9 0 1 1 10 3a8 8 0 0 0 11 11Z",
    city: "m12 2 10 6v9l-10 5-10-5V8zM2 8l10 5 10-5M12 13v9",
    watch:
      "M5 6q7-3 14 0v12q-7 3-14 0zM8 5l1-3h6l1 3M8 19l1 3h6l1-3M12 9v3l2 1",
    necklace: "M3 3q3 11 9 11t9-11M15 17a3 3 0 1 1-6 0 3 3 0 0 1 6 0",
    earbuds:
      "M8 12a4 4 0 1 1 2-4v11a1 1 0 0 1-2 0zM16 12a4 4 0 1 0-2-4v11a1 1 0 0 0 2 0z",
    room: "m2 11 10-9 10 9M5 9v12h14V9M9 21v-7h6v7",
    chat: "M20 14a4 4 0 0 1-4 4h-6l-6 4V7a4 4 0 0 1 4-4h8a4 4 0 0 1 4 4z",
    send: "M12 20V4m-7 7 7-7 7 7",
    down: "m5 9 7 7 7-7",
    refresh: "M20 9a8 8 0 1 0 0 6m0-12v6h-6",
    cell: "m12 2 9 5v10l-9 5-9-5V7z",
    more: "M4 12h1m6.5 0h1M19 12h1",
  };
  const icon = (k) =>
    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${icons[k] || icons.cell}"/></svg>`;
  const e = (v) =>
    String(v ?? "").replace(
      /[&<>"']/g,
      (c) =>
        ({
          "&": "&amp;",
          "<": "&lt;",
          ">": "&gt;",
          '"': "&quot;",
          "'": "&#39;",
        })[c],
    );
  const clock = (stamp) =>
    new Date(stamp).toLocaleTimeString([], {
      hour: "2-digit",
      minute: "2-digit",
      hour12: false,
    });
  const date = (stamp) =>
    new Date(stamp).toLocaleDateString([], {
      weekday: "long",
      day: "numeric",
      month: "long",
    });
  const button = (act, label, cls = "", id = "") =>
    `<button type="button" data-do="${act}" data-id="${e(id)}" class="${cls}">${e(label)}</button>`;
  const field = (label, id, v = "", type = "text") =>
    `<label class="field">${e(label)}<input id="${id}" type="${type}" value="${e(v)}" autocomplete="off"></label>`;
  const options = (items, value) =>
    items
      .map(
        ([k, label]) =>
          `<option value="${e(k)}" ${String(k) === String(value) ? "selected" : ""}>${e(label)}</option>`,
      )
      .join("");
  const select = (label, id, items, v) =>
    `<label class="field">${e(label)}<select id="${id}">${options(items, v)}</select></label>`;
  const toggle = (id, title, on) =>
    `<label class="line">${e(title)}<input type="checkbox" id="${id}" ${on ? "checked" : ""}></label>`;
  const block = (title, hint, act = "") =>
    `<div class="between heading"><div><h1>${e(title)}</h1><p>${e(hint)}</p></div>${act}</div>`;
  const row = (symbol, title, desc, actions = "", tone = "") =>
    `<div class="line"><div class="row"><span class="tile ${tone}">${icon(symbol)}</span><div><h3>${e(title)}</h3><small>${e(desc)}</small></div></div>${actions}</div>`;
  const blank = (symbol, title, desc, actions = "") =>
    `<section class="blank">${icon(symbol)}<h2>${e(title)}</h2><p>${e(desc)}</p>${actions}</section>`;
  const labels = {
    timeline: "Timeline",
    tasks: "Tasks",
    devices: "Devices",
    practice: "Training",
    more: "More",
  };
  const routes = ["South gate", "Guest house", "Academy", "Citadel"];
  const apps = ["Timer", "Alarm", "Steps", "Music", "Stopwatch", "Weather"];
  const faces = ["Cell", "Digital", "City"];
  const status = (v) =>
    String(v || "")
      .replaceAll("_", " ")
      .replace(/^./, (c) => c.toUpperCase());
  const identity = () =>
    Array.from(crypto.getRandomValues(new Uint8Array(16)), (n) =>
      n.toString(16).padStart(2, "0"),
    ).join("");
  globalThis.mountThoth = function (host, opts) {
    const root = host.shadowRoot || host.attachShadow({ mode: "open" });
    const $ = (s) => root.querySelector(s),
      value = (id) => $("#" + id).value,
      checked = (id) => $("#" + id).checked;
    const nav = (k) =>
      `<button data-do="nav" data-id="${k}" aria-label="${labels[k]}" title="${labels[k]}">${icon(k)}<span>${labels[k]}</span></button>`;
    root.innerHTML = `<link rel="stylesheet" href="${e(opts.css)}"><div class="frame">
 <nav><div class="brand"><img src="${e(opts.avatar)}" alt=""><span>Thothcraft</span></div>
 <div class="tabs">${nav("timeline")}${nav("tasks")}</div><div class="tools">${nav("practice")}${nav("devices")}${nav("more")}</div></nav>
 <main><article aria-live="polite"></article></main>
 <aside><div class="chathead row"><div class="row"><img class="avatar" src="${e(opts.avatar)}" alt=""><div><h2>Thoth</h2><small id="presence">Connecting</small></div></div><button class="mobile plain" aria-label="Collapse chat" data-do="collapse">${icon("down")}</button></div>
 <div id="messages" role="log"></div>
 <form><button type="button" class="mobile plain open" aria-label="Open chat" data-do="chat">${icon("chat")}</button><button type="button" class="plain" data-do="task-mode" aria-label="Request a task" title="Request a task">${icon("tasks")}</button><textarea rows="1" id="draft" aria-label="Message Thoth" placeholder="Message Thoth"></textarea><button aria-label="Send" class="primary">${icon("send")}</button></form></aside>
 <button id="notice" role="status" hidden></button></div>`;
    let page = opts.initial || "timeline",
      state = null,
      stopped = false,
      polling = false,
      needsSync = false,
      toastTimer,
      readTimer,
      events = null,
      error = "",
      lastMsg = "",
      taskMode = false;
    let radio = null,
      readings = {},
      city = null,
      lesson = { name: "", blocks: [] },
      plan = null,
      style = null,
      trial = null,
      oauth = false,
      mark = 0,
      hand = 0,
      seen = {},
      busy = false;
    const bag = new AbortController(),
      listen = (target, k, fn) =>
        target.addEventListener(k, fn, { signal: bag.signal });
    const talk = (action, data = {}) =>
      opts.request({ action, data, device_id: opts.id });
    const say = (msg) => {
      const n = $("#notice");
      if (!n) return;
      n.hidden = false;
      n.textContent = msg;
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => (n.hidden = true), 5000);
    };
    const fail = (err) =>
      say(
        err?.response?.data?.detail ||
          err.message ||
          "Could not reach Edge Brain",
      );
    const expanded = (open) => {
      $("aside").classList.toggle("expanded", open);
      if (open) $("#messages").scrollTop = $("#messages").scrollHeight;
    };
    function chat() {
      const box = $("#messages"),
        bottom = box.scrollHeight - box.scrollTop - box.clientHeight < 80;
      const html =
        state?.turns
          ?.map(
            (t) =>
              `<div class="bubble mine">${e(t.question)}</div><div class="bubble">${e(t.answer || { queued: "Thinking…", streaming: "Thinking…", error: "Couldn’t respond. Try again." }[t.status] || status(t.status))}</div>`,
          )
          .join("") ||
        `<div class="hello"><img src="${e(opts.avatar)}" alt=""><h2>What’s on your mind?</h2><p>Ask a question or describe a task.</p></div>`;
      if (html !== lastMsg) {
        box.innerHTML = html;
        if (bottom || !lastMsg) box.scrollTop = box.scrollHeight;
        lastMsg = html;
      }
      $("#presence").textContent = state?.presence
        ? "Edge Brain · " + status(state.presence)
        : "Disconnected";
    }
    function timeline() {
      let list =
        events?.minutes?.flatMap((m) =>
          m.observations.map((o) => ({ ...o, ts: o.ts || m.minute })),
        ) || [];
      const when = date(Date.now());
      return (
        block("Timeline", when, button("reload", "Refresh")) +
        (!events
          ? blank(
              "timeline",
              error || "Loading activity…",
              error ? "Refresh to try again." : "",
            )
          : !list.length
            ? blank(
                "timeline",
                "No activity in the last two hours",
                "New activity from connected devices appears here.",
                button("nav", "See devices", "", "devices"),
              )
            : `<div class="overline">Last two hours</div><section>${list
                .slice(0, 200)
                .map(
                  (o) =>
                    `<div class="event"><time>${clock(o.ts)}</time><div class="pin"></div><div><h3>${e(o.label || o.kind)}</h3><small>${e([o.device, o.kind].filter(Boolean).join(" · "))}</small></div></div>`,
                )
                .join(
                  "",
                )}${list.length > 200 || events.truncated ? "<p>Showing the most recent 200 items. Open the detailed timeline for earlier events.</p>" : ""}</section>`)
      );
    }
    function steps(items, id = "") {
      return `<div class="steps">${items.map((s, i) => `<div class="step ${e(s.status || "")}"><h3>${e(s.title)}</h3><small>${e(status(s.status))}${s.needs?.length ? " · After " + s.needs.map((n) => items.findIndex((t) => t.id === n) + 1).join(", ") : ""}</small>${s.verified ? `<p class="good">${e(s.verified)}</p>` : ""}${s.ask && s.status === "waiting" ? `<p>${e(s.ask)}</p><div class="flow">${s.kind === "approve" ? button("approve", "Approve", "primary", i) + button("reject", "Decline", "danger", i) : s.kind === "integration" ? button("nav", "Connect Google", "", "more") : `<input placeholder="Your response" aria-label="Your response">${button("answer", "Reply", "primary", i)}`}</div>` : ""}</div>`).join("")}</div>`;
    }
    function tasks() {
      return (
        block(
          "Tasks",
          "Ask Thoth to plan a task in chat.",
          button("task-mode", "Ask Thoth", "primary"),
        ) +
        (state.tasks
          .map((t) => {
            let actions =
              {
                pending_approval: [["launch", "Approve & start"]],
                failed: [["retry", "Retry"]],
                paused: [["resume", "Resume"]],
                running: [["pause", "Pause"]],
                queued: [["pause", "Pause"]],
              }[t.status] || [];
            if (!["done", "failed", "cancelled"].includes(t.status))
              actions.push(["stop", "Stop"]);
            const params = t.parameters
              ? [
                  ...new Set(
                    t.parameters.map((p) =>
                      Object.entries(p)
                        .map(([k, v]) => k + " · " + v)
                        .join("\n"),
                    ),
                  ),
                ].join("\n")
              : "";
            return `<section data-task="${e(t.id)}"><div class="between"><h2>${e(t.title)}</h2><small>${t.progress.done}/${t.progress.total}</small></div><progress max="${t.progress.total || 1}" value="${t.progress.done}"></progress>
   <details ${["pending_approval", "waiting", "running", "failed"].includes(t.status) ? "open" : ""}><summary>${e(status(t.status))}</summary>${steps(t.steps, t.id)}${params ? `<p style="white-space:pre-wrap">${e(params)}</p>` : ""}${t.error ? `<p class="warn">${e(t.error)}</p>` : ""}</details>
   <div class="flow section">${actions.map(([a, l]) => button("control", l, a === "stop" ? "danger" : "primary", a)).join("")}</div></section>`;
          })
          .join("") ||
          blank(
            "tasks",
            "No tasks yet",
            "Try asking Thoth to prepare a document or run a saved routine.",
            button("nav", "Train a routine", "", "train"),
          ))
      );
    }
    function devices() {
      return (
        block("Devices", "Signed in to this Edge Brain") +
        `<section>${state.devices
          .map(
            (
              d,
            ) => `<details><summary>${e(d.name)}${d.id === opts.id ? " · This device" : ""}</summary>
   ${row(d.kind, d.online ? "Online" : "Last seen " + new Date(d.seen * 1000).toLocaleString(), d.connected.join(" · ") || { phone: "Phone", chrome: "Chrome", pc: "Computer" }[d.kind], d.online && d.id !== opts.id ? button("handoff", "Move chat", "", d.id) : "")}
   <div class="line"><input aria-label="Device name" maxlength="48" value="${e(d.name)}">${button("rename", "Rename", "", d.id)}</div>
   <div class="line">${button("alerts", d.alerts ? "Mute alerts" : "Enable alerts", "", d.id)}${button("remove", "Remove", "danger", d.id)}</div></details>
   <small>${d.online ? '<span class="online"></span>Online' : "Offline"} · ${e(d.kind === "pc" ? "Computer" : d.kind === "phone" ? "Phone" : "Chrome")} · ${e(d.id.slice(0, 6))}</small>`,
          )
          .join("")}
   <p>To add a phone or computer, sign in to the same Edge Brain on that device.</p></section>
   <h2 class="section">Wearables</h2><section>${["watch", "necklace", "earbuds"]
     .map((k, i) => {
       const via = state.devices
         .filter((d) => d.online && d.connected.includes(k))
         .map((d) => d.name);
       return row(
         k,
         ["PineTime", "Necklace", "PineBuds"][i],
         via.length
           ? "Connected through " + via.join(", ")
           : [
               "Watch face and alerts",
               "Audio recording only",
               "Audio through your phone",
             ][i],
         k === "watch"
           ? button("nav", "Customize", "", "watch")
           : opts.kind === "phone"
             ? button("pair", "Manage", "", k)
             : "",
         "violet",
       );
     })
     .join(
       "",
     )}${opts.kind === "phone" ? button("pair", "Pair or manage devices", "", "fleet") : "<p>Manage Bluetooth connections from your phone.</p>"}</section>
   <h2 class="section">Room1</h2><section>${row("room", "Room1", "Radar · CSI · ESP32-C6", button("nav", "Appliances", "", "room"), "green")}${opts.kind === "phone" ? button("pair", "Room sensors and calibration", "", "room") : ""}</section>`
      );
    }
    function appliances() {
      let out = block(
        "Appliances",
        "Room1 · ESP32-C6 Zigbee",
        button("reload", "Refresh"),
      );
      if (!radio)
        return (
          out +
          blank(
            "room",
            error || "Contacting Room1…",
            error ? "Check the coordinator and Room1 connection." : "",
          )
        );
      return (
        out +
        `<section>${row("room", radio.joining ? "Discovery open" : "Discover a device", radio.joining ? radio.joining + " seconds left · Set appliance to pair" : "Pair compatible switches and lights", button(radio.joining ? "close" : "open", radio.joining ? "Close" : "Discover", "primary"))}</section>` +
        (radio.devices
          .map(
            (
              d,
            ) => `<section data-target="${e(d.id)}"><h2>${e(d.name)}</h2><small>${e(d.id)}</small><div class="line">${readings[d.id] ?? "Power unknown"}${button("read", "Read")}${button("on", "On")}${button("off", "Off")}</div>
  <details><summary>Manage</summary><div class="line"><input aria-label="Name" value="${e(d.name)}" maxlength="48">${button("alias", "Rename")}</div><small>Dimmable lights only</small><div class="line"><input aria-label="Brightness" type="range" min="1" max="100" value="60"><output>60%</output>${button("level", "Apply")}</div>${button("unpair", "Remove from network", "danger")}</details></section>`,
          )
          .join("") ||
          blank(
            "room",
            "No paired appliances",
            "Start discovery, then put the device into pairing mode.",
          ))
      );
    }
    function watch() {
      style ??= { ...state.watch };
      return (
        block("PineTime", "Changes sync through a connected phone.") +
        `<section><div class="watch"><div id="symbol"></div><b>THOTHCRAFT</b><strong id="time"></strong><small>${e(new Date().toLocaleDateString([], { weekday: "short", day: "numeric", month: "short" }))}</small></div><div class="options">${select(
          "Watch face",
          "face",
          faces.map((f, i) => [i, f]),
          style.face,
        )}${field("Accent", "color", style.color, "color")}</div></section>
  <h2 class="section">Favorite apps</h2><section>${apps.map((a, i) => toggle("app" + i, a, style.apps & (1 << i))).join("")}<p>Favorites appear first when you reopen the launcher.</p></section>
  <h2 class="section">Notifications</h2><section>${toggle("watchTasks", "Task updates", style.tasks)}${toggle("watchDream", "Reality checks", style.reminders)}</section>
  <div class="flow">${button("style", "Save to Edge Brain", "primary")}${opts.kind === "phone" ? button("pair", "Connect watch", "", "watch") + button("test", "Test alert") : ""}</div>`
      );
    }
    function sample() {
      if (!$("#time")) return;
      const mode = Number(value("face"));
      $("#symbol").innerHTML =
        mode === 1 ? "" : icon(mode === 2 ? "city" : "cell");
      $(".watch").style.color = value("color");
      $("#time").textContent = clock(Date.now());
    }
    function practice() {
      return (
        block("Training", "Choose what to practice.") +
        `<section>${row("tasks", "Task training", state.lessons.length + " saved routines", button("nav", "Open", "", "train"))}${row("city", "Minecraft", "Living City routes", button("nav", "Open", "", "city"), "green")}${row("moon", "Lucid dreaming", "Reality checks and recall", button("nav", "Open", "", "dream"), "violet")}</section>`
      );
    }
    function requiresPage(l) {
      return l.blocks.some((b) => b.template === "browser.brief");
    }
    function training() {
      return (
        block(
          "Task training",
          "Teach Thoth a repeatable sequence.",
          button("new", "Train", "primary"),
        ) +
        `<section>${row("practice", "Demonstrate", "Record switch and alert preferences.", button("record", "Record"))}${opts.page ? row("chrome", "Research brief", "Read, summarize and save a page locally.", button("brief", "Set up")) : ""}</section>` +
        (state.lessons
          .map(
            (l, i) =>
              `<section><h2>${e(l.name)}</h2>${steps(l.steps)}<div class="flow">${requiresPage(l) && !opts.page ? "<small>Run from Chrome</small>" : button("run", requiresPage(l) ? "Share page & review" : "Review & run", "primary", i)}${button("edit", "Edit", "", i)}${button("forget", "Delete", "danger", i)}</div></section>`,
          )
          .join("") ||
          blank(
            "practice",
            "Teach a routine",
            "Choose up to eight actions, preview the order, then save. You can ask Thoth to run it by name.",
          ))
      );
    }
    function record() {
      return (
        block(
          "Demonstrate",
          "Record up to eight steps. Devices stay unchanged.",
        ) +
        `<section><h2>Room1</h2>${radio?.devices?.length ? radio.devices.map((d) => row("room", d.name, d.id, `<div class="flow">${button("capture", "On", "", d.id)}${button("capture", "Off", "", d.id)}</div>`)).join("") : `<p>${e(error || "No switches found.")}</p>${button("reload", "Check Room1")}`}</section>
   <section>${row("devices", "Device alerts", "On the device running the routine", `<div class="flow">${button("capture", "On")}${button("capture", "Off")}</div>`)}</section>
   <section><h2>Recorded steps · ${lesson.blocks.length}/8</h2>${steps(lesson.blocks.map((x) => ({ title: x.template === "room.switch" ? (radio?.devices.find((d) => d.id === x.params.endpoint)?.name || x.params.endpoint) + " · " + x.params.power : "Alerts · " + x.params.alerts })))}
   ${lesson.blocks.length ? button("review", "Review steps", "primary") + button("undo", "Undo", "plain") : "<p>Choose a device action to begin.</p>"}</section>`
      );
    }
    function collect() {
      lesson.name = value("name").trim();
      lesson.blocks.forEach((b, i) => {
        for (const k of Object.keys(b.params))
          b.params[k] = value("p" + i + k).trim();
      });
    }
    function editor() {
      const templates = Object.entries(state.catalog)
        .filter(([k]) => k !== "browser.brief" || opts.page)
        .map(([k, v]) => [k, v.title]);
      return (
        block("Train a routine", "The preview runs no commands.") +
        `<section>${field("Routine name", "name", lesson.name)}</section>` +
        lesson.blocks
          .map(
            (b, i) =>
              `<section><div class="between"><h3>${i + 1} · ${e(state.catalog[b.template].title)}</h3><div class="flow">${i ? button("up", "Move up", "plain", i) : ""}${button("delete", "Remove", "plain", i)}</div></div>${Object.entries(
                state.catalog[b.template].params,
              )
                .map(([k, h]) => {
                  const id = "p" + i + k,
                    v = b.params[k];
                  if (b.template === "device.alerts")
                    return select(
                      "Alerts",
                      id,
                      [
                        ["off", "Mute"],
                        ["on", "Enable"],
                      ],
                      v,
                    );
                  if (b.template === "room.switch")
                    return k === "power"
                      ? select(
                          "Power",
                          id,
                          [
                            ["on", "On"],
                            ["off", "Off"],
                          ],
                          v,
                        )
                      : radio?.devices?.length &&
                          (!v || radio.devices.some((d) => d.id === v))
                        ? select(
                            "Switch",
                            id,
                            radio.devices.map((d) => [
                              d.id,
                              d.name + " · " + d.id,
                            ]),
                            v,
                          )
                        : field(h, id, v);
                  return `<label class="field">${e(h)}<textarea id="${id}" rows="2" maxlength="4000">${e(v)}</textarea></label>`;
                })
                .join("")}</section>`,
          )
          .join("") +
        `<section>${lesson.blocks.length < 8 ? `<div class="line"><select id="add" aria-label="Choose action">${options(templates, "")}</select>${button("add", "Add step")}</div>` : ""}${lesson.blocks.length ? button("preview", "Preview routine", "primary") : ""}</section>` +
        (plan
          ? `<section id="preview"><h2>${e(plan.name)}</h2>${steps(plan.steps)}${button("save", state.lessons.some((l) => l.name.toLowerCase() === plan.name.toLowerCase()) ? "Replace saved routine" : "Save routine", "primary")}</section>`
          : "")
      );
    }

    function minecraft() {
      const r = city?.report,
        active = r?.rehearsal;
      return (
        block("Minecraft", "Living City", button("reload", "Refresh")) +
        `<section><img class="cover" alt="Living City" src="${e(opts.city)}"><h2>Find a landmark</h2>
   <p>Join your Bedrock world and follow the coordinates in the game. Pause for a reality check when you arrive.</p>
   ${
     r?.status === "ready"
       ? `<p class="good">World day ${e(r.day)} · Report ${e(city.ageSeconds)}s ago</p>${field("Gamertag", "player", active?.player)}${select(
           "Destination",
           "destination",
           routes.map((v, i) => [i, v]),
           active?.destination,
         )}<div class="section">${button("rehearse", "Send route", "primary")}</div>`
       : `<p class="warn">${e(error || "Waiting for the world report…")}</p>`
   }</section>
   ${active ? `<section>${row("city", routes[active.destination], active.player + " · " + status(active.status), active.status === "arrived" ? button("nav", "Practice", "", "dream") : "", "green")}</section>` : ""}`
      );
    }
    function dream() {
      const d = state.dream,
        hours = Array.from({ length: 24 }, (_, i) => [
          i,
          String(i).padStart(2, "0") + ":00",
        ]);
      return (
        block(
          "Lucid dreaming",
          "Practice during the day. Record recall after waking.",
        ) +
        `<section><h2>Reality check</h2>${
          !trial
            ? `<p>Read the clock, look away and check it again.</p><div class="section">${button("check", "Begin", "primary")}</div>`
            : `<div class="clock">${e(trial.phase === 1 ? trial.first : trial.second)}</div>${trial.phase === 1 ? button("again", "Look again", "primary") : `<div class="flow">${button("result", "Time changed", "", "changed")}${button("result", "Same time", "", "same")}</div>`}`
        }</section>
  <section><h2>Morning recall</h2><div class="flow section">${button("result", "Remembered", "", "recalled")}${button("result", "No recall", "", "no recall")}${button("result", "Lucid", "", "lucid")}</div></section>
  <section>${toggle("enabled", "Daytime reminders", d.enabled)}${select(
    "Every",
    "interval",
    [30, 60, 90, 120, 180, 240].map((i) => [i, i + " minutes"]),
    d.interval,
  )}
  <div class="options">${select("Quiet from", "start", hours, d.start)}${select("Until", "end", hours, d.end)}</div><p>${e(Intl.DateTimeFormat().resolvedOptions().timeZone)} · Received while the workspace is open.</p><div class="section">${button("dream", "Save schedule", "primary")}</div></section>
  <h2 class="section">Recent practice</h2><section>${
    state.history
      .slice(0, 8)
      .map(
        (h) =>
          `<div class="line">${e(h.result)}<small>${e(new Date(h.at * 1000).toLocaleString())}</small></div>`,
      )
      .join("") || "<p>No exercises recorded yet.</p>"
  }</section>`
      );
    }
    function more() {
      return (
        block("More", "Edge Brain") +
        `<section>${row("cell", "Google", state.google || "Drive and Calendar", button("google", state.google ? "Change" : "Connect"))}
   ${oauth ? `<p>After signing in, paste the full localhost address from your browser. The redirect page may be blank.</p>${field("Redirect address", "redirect", "", "password")}${button("finish", "Finish sign-in", "primary")}` : ""}
   ${row("pc", "Notes", "Open your vault in Obsidian.")}</section><section>${row("timeline", opts.kind === "chrome" ? "Browser tools" : "Detailed workspace", opts.kind === "chrome" ? "Page context and automation" : "History and advanced controls", button("advanced", "Open"))}</section>`
      );
    }
    const renderers = {
      timeline,
      tasks,
      devices,
      room: appliances,
      watch,
      practice,
      train: training,
      record,
      editor,
      city: minecraft,
      dream,
      more,
    };
    function draw() {
      if (stopped) return;
      const a = $("article");
      if (!state) {
        a.innerHTML = blank(
          "cell",
          error || "Connecting to Edge Brain…",
          "",
          error
            ? button("reload", "Retry") +
                button("advanced", "Open detailed workspace")
            : "",
        );
        return;
      }
      $("form").hidden = !!state.removed;
      if (state.removed) {
        expanded(false);
        a.innerHTML = blank(
          "devices",
          "This device was removed",
          "Rejoin to show it on your devices list.",
          button("join", "Rejoin", "primary"),
        );
        return;
      }
      const tab =
        {
          room: "devices",
          watch: "devices",
          train: "practice",
          record: "practice",
          editor: "practice",
          dream: "practice",
          city: "practice",
        }[page] || page;
      for (const b of root.querySelectorAll("nav button")) {
        b.classList.toggle("current", b.dataset.id === tab);
        b.setAttribute("aria-pressed", String(b.dataset.id === tab));
      }
      a.innerHTML =
        (tab !== page
          ? button(
              "nav",
              "‹ " + (page === "editor" ? "Task training" : labels[tab]),
              "plain",
              page === "editor" ? "train" : tab,
            )
          : "") + renderers[page]();
      if (page === "watch") {
        sample();
        if (state.watchError) {
          const warning = document.createElement("p");
          warning.className = "warn";
          warning.textContent = state.watchError;
          a.prepend(warning);
        }
      }
    }
    async function load() {
      const active = page;
      try {
        if (page === "timeline") events = await talk("timeline");
        if (page === "room" || page === "record")
          radio = await talk("room", { action: "list" });
        if (page === "city") city = await talk("city");
        error = "";
      } catch (err) {
        error = err.message || "Service unavailable";
        if (active === "room" || active === "record") radio = null;
        if (active === "city") city = null;
        if (active === "timeline") events = null;
      }
      if (page === active && !stopped) draw();
    }
    function go(next) {
      $("#notice").hidden = true;
      page = next;
      error = "";
      style = null;
      trial = null;
      expanded(false);
      draw();
      $("main").scrollTop = 0;
      if (["timeline", "room", "city", "record"].includes(page)) void load();
    }
    function notices() {
      const self = state.devices.find((d) => d.id === opts.id);
      if (state.handoff?.at > hand && state.now - state.handoff.at < 90) {
        hand = state.handoff.at;
        expanded(true);
        say("Chat moved from " + state.handoff.from);
      }
      if (
        self?.alerts &&
        state.dream.enabled &&
        state.dream.cue > mark &&
        state.now - state.dream.cue < 70
      ) {
        mark = state.dream.cue;
        say("Reality check · Read the time twice");
        if (state.watch.reminders) opts.alert?.("Read the time twice");
      }
      for (const t of state.tasks) {
        if (
          self?.alerts &&
          seen[t.id] &&
          seen[t.id] !== t.status &&
          ["done", "failed", "waiting"].includes(t.status)
        ) {
          const msg = t.title + " · " + status(t.status);
          say(msg);
          if (state.watch.tasks) opts.alert?.(msg);
        }
        seen[t.id] = t.status;
      }
    }
    async function sync(force = false, join = false) {
      if (polling) {
        needsSync = true;
        return;
      }
      polling = true;
      try {
        const next = await talk(join ? "join" : "sync", {
          kind: opts.kind,
          name: opts.name,
          connected: [],
        });
        if (stopped) return;
        const first = !state || state.removed,
          changed = JSON.stringify(state?.tasks) !== JSON.stringify(next.tasks);
        const devicesChanged =
          JSON.stringify(
            state?.devices?.map((d) => [
              d.id,
              d.name,
              d.alerts,
              d.online,
              d.connected,
            ]),
          ) !==
          JSON.stringify(
            next.devices?.map((d) => [
              d.id,
              d.name,
              d.alerts,
              d.online,
              d.connected,
            ]),
          );
        state = next;
        chat();
        if (first && opts.compact) expanded(true);
        if (page === "devices" && devicesChanged && !$("details[open]")) draw();
        if (state.removed) {
          draw();
          return;
        }
        notices();
        if (
          first ||
          force ||
          (page === "tasks" &&
            changed &&
            !root.activeElement?.matches("input,textarea"))
        )
          draw();
        if (first && page === "timeline") await load();
      } catch (err) {
        if (!stopped) {
          $("#presence").textContent = "Edge Brain offline";
          if (!state) {
            error = err.message;
            draw();
          } else if (force) fail(err);
        }
      } finally {
        polling = false;
        if (needsSync && !stopped) {
          needsSync = false;
          void sync(true);
        }
      }
    }
    async function run(b) {
      const { do: a, id } = b.dataset;
      const t = b.closest("[data-task]")?.dataset.task,
        device = b.closest("[data-target]")?.dataset.target;
      if (a === "nav") {
        go(id);
        return;
      }
      if (a === "advanced") {
        opts.advanced();
        return;
      }
      if (a === "chat" || a === "collapse") {
        expanded(a === "chat");
        return;
      }
      if (a === "task-mode") {
        taskMode = !taskMode || b.closest("article") !== null;
        expanded(true);
        $("#draft").placeholder = taskMode
          ? "Describe the task"
          : "Message Thoth";
        $("form [data-do=task-mode]").classList.toggle("primary", taskMode);
        $("#draft").focus();
        return;
      }
      if (a === "join") {
        await sync(true, true);
        return;
      }
      if (a === "reload") {
        if (!state) return sync(true);
        await load();
        return;
      }
      if (a === "pair") {
        opts.pair(id);
        return;
      }
      if (a === "test") {
        await opts.test();
        say("Alert sent to watch");
        return;
      }
      if (
        ["remove", "unpair", "forget"].includes(a) &&
        !b.classList.contains("confirm")
      ) {
        b.classList.add("confirm");
        const old = b.textContent;
        b.textContent = "Confirm removal";
        setTimeout(() => {
          b.classList.remove("confirm");
          b.textContent = old;
        }, 5000);
        return;
      }
      if (["remove", "alerts", "handoff", "rename"].includes(a)) {
        const d = state.devices.find((v) => v.id === id);
        await talk(a, {
          id,
          ...(a === "rename"
            ? { name: b.previousElementSibling.value }
            : a === "alerts"
              ? { enabled: !d.alerts }
              : {}),
        });
        if (a === "handoff") say("Chat sent to " + d.name);
      } else if (["control", "approve", "reject", "answer"].includes(a)) {
        const step = state.tasks.find((v) => v.id === t).steps[Number(id)];
        const command =
          a === "control"
            ? { action: id }
            : a === "answer"
              ? {
                  action: a,
                  step: step.id,
                  text: b.previousElementSibling.value,
                }
              : { action: "approve", step: step.id, approve: a === "approve" };
        await talk("control", { id: t, command });
      } else if (
        [
          "open",
          "close",
          "read",
          "on",
          "off",
          "level",
          "alias",
          "unpair",
        ].includes(a)
      ) {
        const op =
          { on: "power", off: "power", alias: "rename", unpair: "remove" }[a] ||
          a;
        const data = { action: op, id: device };
        if (op === "power") data.value = a === "on";
        if (op === "level")
          data.value = Number(b.parentElement.querySelector("input").value);
        if (op === "rename") data.name = b.previousElementSibling.value;
        const r = await talk("room", data);
        if (typeof r.power === "boolean")
          readings[device] = r.power ? "On" : "Off";
        if (r.level) say("Brightness confirmed · " + r.level + "%");
        if (a === "unpair") delete readings[device];
        await load();
        return;
      } else if (a === "style") {
        const config = {
          face: Number(value("face")),
          color: value("color"),
          apps: apps.reduce(
            (v, _, i) => v + (checked("app" + i) ? 1 << i : 0),
            0,
          ),
          tasks: checked("watchTasks"),
          reminders: checked("watchDream"),
        };
        await talk("watch", config);
        style = config;
        say("Watch preferences saved");
      } else if (a === "record") {
        lesson = { name: "", blocks: [] };
        plan = null;
        go("record");
        return;
      } else if (a === "capture") {
        if (lesson.blocks.length === 8) {
          say("Eight steps recorded. Review the routine to continue.");
          return;
        }
        const power = b.textContent.toLowerCase();
        lesson.blocks.push(
          id
            ? { template: "room.switch", params: { endpoint: id, power } }
            : { template: "device.alerts", params: { alerts: power } },
        );
        draw();
        return;
      } else if (a === "undo") {
        lesson.blocks.pop();
        draw();
        return;
      } else if (a === "review") {
        go("editor");
        return;
      } else if (a === "brief") {
        lesson = {
          name: "Research brief",
          blocks: [
            { template: "browser.brief", params: { title: "Research brief" } },
          ],
        };
        plan = null;
        go("editor");
        return;
      } else if (a === "new" || a === "edit") {
        const l = state.lessons[id];
        lesson = l
          ? JSON.parse(JSON.stringify({ name: l.name, blocks: l.blocks }))
          : { name: "", blocks: [] };
        plan = null;
        go("editor");
        return;
      } else if (["add", "up", "delete", "preview", "save"].includes(a)) {
        collect();
        if (a === "save") {
          await talk("save", { ...lesson, digest: plan.digest });
          await sync();
          go("train");
          return;
        }
        plan = null;
        if (a === "add") {
          const template = value("add");
          if (template === "room.switch" && !radio) {
            radio = await talk("room", { action: "list" });
            if (page !== "editor") return;
          }
          lesson.blocks.push({
            template,
            params: Object.fromEntries(
              Object.keys(state.catalog[template].params).map((k) => [k, ""]),
            ),
          });
        } else if (a === "up")
          lesson.blocks.splice(
            id - 1,
            0,
            ...lesson.blocks.splice(Number(id), 1),
          );
        else if (a === "delete") lesson.blocks.splice(Number(id), 1);
        else plan = await talk("preview", lesson);
        draw();
        if (plan) $("#preview")?.scrollIntoView({ block: "nearest" });
        return;
      } else if (a === "forget" || a === "run") {
        const entry = state.lessons[id];
        const data = { name: entry.name };
        if (a === "run" && requiresPage(entry)) data.page = await opts.page();
        await talk(a, data);
        await sync(true);
        if (a === "run") go("tasks");
        return;
      } else if (a === "rehearse") {
        await talk(a, {
          player: value("player"),
          destination: Number(value("destination")),
        });
        say("Route queued. Refresh for the world’s response.");
        return;
      } else if (a === "check") {
        const stamp = Date.now();
        trial = {
          phase: 1,
          first: clock(stamp),
          second: clock(stamp + (Math.random() < 0.5 ? 0 : 420000)),
        };
        draw();
        return;
      } else if (a === "again") {
        trial.phase = 2;
        draw();
        return;
      } else if (a === "result") {
        await talk("practice", { result: id });
        if (trial && trial.phase === 2 && ["changed", "same"].includes(id))
          say(
            (id === "same") === (trial.first === trial.second)
              ? "Correct"
              : "The clock read " + trial.first + " then " + trial.second,
          );
        trial = null;
      } else if (a === "dream") {
        await talk(a, {
          enabled: checked("enabled"),
          zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
          start: +value("start"),
          end: +value("end"),
          interval: +value("interval"),
        });
        say("Schedule saved");
      } else if (a === "google") {
        const r = await talk("google_start");
        await opts.google(r.url);
        oauth = true;
        draw();
        return;
      } else if (a === "finish") {
        await talk("google_finish", { url: value("redirect") });
        oauth = false;
        say("Google connected to Edge Brain");
      }
      await sync(true);
    }
    listen(root, "click", async (event) => {
      const b = event.target.closest("button");
      if (!b) return;
      if (b.id === "notice") {
        b.hidden = true;
        return;
      }
      if (!b.dataset.do || b.disabled || busy) return;
      busy = true;
      b.disabled = true;
      try {
        await run(b);
      } catch (err) {
        fail(err);
      } finally {
        b.disabled = false;
        busy = false;
      }
    });
    listen(host, "thoth-focus", ({ detail }) => {
      if (detail === "timeline") {
        go("timeline");
        return;
      }
      taskMode = detail === "task";
      expanded(true);
      $("#draft").placeholder = taskMode
        ? "Describe the task"
        : "Message Thoth";
      $("form [data-do=task-mode]").classList.toggle("primary", taskMode);
      $("#draft").focus();
    });
    listen(root, "input", (event) => {
      if (event.target.matches("input[type=range]"))
        event.target.nextElementSibling.textContent = event.target.value + "%";
      if (page === "watch") sample();
      if (page === "editor" && event.target.closest("article")) {
        plan = null;
        $("#preview")?.remove();
      }
    });
    listen($("#draft"), "keydown", (evt) => {
      if (evt.key === "Enter" && !evt.shiftKey && !evt.isComposing) {
        evt.preventDefault();
        $("form").requestSubmit();
      }
    });
    listen($("form"), "submit", async (evt) => {
      evt.preventDefault();
      const box = $("#draft"),
        text = box.value.trim();
      if (!text || box.disabled) return;
      box.disabled = true;
      try {
        await talk("chat", {
          text: (taskMode ? "/task " : "") + text,
          turn_id: identity(),
        });
        box.value = "";
        box.placeholder = "Message Thoth";
        taskMode = false;
        $("form [data-do=task-mode]").classList.remove("primary");
        expanded(true);
        await sync();
        $("#messages").scrollTop = $("#messages").scrollHeight;
      } catch (err) {
        fail(err);
      } finally {
        box.disabled = false;
      }
    });
    draw();
    void sync();
    const timer = setInterval(() => {
      if (!document.hidden && !busy) {
        void sync();
        sample();
      }
    }, 5000);
    readTimer = setInterval(() => {
      if (
        !document.hidden &&
        !busy &&
        state &&
        !state.removed &&
        (page === "timeline" || (page === "room" && radio?.joining)) &&
        !root.activeElement?.matches("input,select,textarea")
      )
        void load();
    }, 10000);
    return () => {
      stopped = true;
      bag.abort();
      clearInterval(timer);
      clearInterval(readTimer);
      clearTimeout(toastTimer);
      root.replaceChildren();
    };
  };
})();
