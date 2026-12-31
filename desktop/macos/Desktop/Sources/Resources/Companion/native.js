// Only native code knows the session credential or network endpoint.
(() => {
  const pending = new Map();
  let seq = 0;
  function send(kind, payload = {}) {
    return new Promise((resolve, reject) => {
      const id = ++seq;
      const timeout = setTimeout(() => {
        pending.delete(id);
        reject(new Error("Edge Brain timed out"));
      }, 45000);
      pending.set(id, { resolve, reject, timeout });
      const message = JSON.stringify({ kind, id, payload });
      const bridge =
        window.webkit?.messageHandlers?.ThothBridge || window.ThothBridge;
      bridge.postMessage(message);
    });
  }
  window.thothReply = (id, data, error) => {
    const job = pending.get(id);
    if (!job) return;
    clearTimeout(job.timeout);
    pending.delete(id);
    if (error) job.reject(new Error(error));
    else job.resolve(data);
  };
  send("ready")
    .then((config) => {
      window.mountThoth(document.querySelector("#workspace"), {
        ...config,
        css: "workspace.css",
        avatar: "thoth.webp",
        city: "city.webp",
        request: (body) => send("request", body),
        advanced: () => send("advanced").catch(() => {}),
        google: (url) => send("google", { url }),
        pair: (target) => send("pair", { target }).catch(() => {}),
        test: () => send("test"),
        alert: (text) => send("alert", { text }).catch(() => {}),
      });
    })
    .catch((err) => {
      document.getElementById("workspace").textContent = err.message;
    });
})();
