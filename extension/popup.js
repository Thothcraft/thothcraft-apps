const $ = (id) => document.getElementById(id);

chrome.runtime.sendMessage({ type: "status" }, (s) => {
  if (chrome.runtime.lastError || !s) {
    $("daemon").textContent = "extension error";
    return;
  }
  $("daemon").textContent = s.ok ? `up — v${s.version}` : "down";
  $("daemon").className = s.ok ? "ok" : "bad";
  $("edge").textContent = s.ok ? (s.edge_reachable ? "reachable" : "unreachable") : "—";
  $("edge").className = s.ok && s.edge_reachable ? "ok" : "bad";
  $("queued").textContent = s.queued_observations ?? "—";
  if (!s.ok && s.error) $("error").textContent = s.error;
});

chrome.storage.local.get({ collecting: true }, (v) => {
  $("collect").checked = v.collecting;
});
$("collect").addEventListener("change", (e) => {
  chrome.storage.local.set({ collecting: e.target.checked });
});
