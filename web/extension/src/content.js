/**
 * Thothcraft Companion — content script.
 *
 * Passive by design: it answers page-content questions for the service
 * worker and never injects UI or records keystrokes. The service worker
 * prefers chrome.scripting.executeScript for one-off reads; this script
 * covers pages that want selection reporting and in-page extraction.
 */

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type === "content:extract") {
    sendResponse(extract());
    return false;
  }
  if (message?.type === "content:selection") {
    sendResponse({ selection: String(window.getSelection?.() || "") });
    return false;
  }
  return false;
});

function extract() {
  const clone = document.body ? document.body.cloneNode(true) : null;
  let text = "";
  if (clone) {
    for (const node of clone.querySelectorAll(
      "script,style,noscript,svg,nav,footer,header,aside",
    )) {
      node.remove();
    }
    text = (clone.innerText || "").replace(/\s+\n/g, "\n").trim();
  }
  return {
    title: document.title || "",
    url: location.href,
    selection: String(window.getSelection?.() || "").slice(0, 8000),
    text: text.slice(0, 12000),
  };
}
