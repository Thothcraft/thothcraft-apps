/**
 * ActivityTracker — digital activity sensing.
 *
 * Follows the active tab's (domain, title) and closes a segment whenever
 * focus moves elsewhere or the machine goes idle. Closed segments become
 * Edge Brain timeline observations in the collector shape the macOS
 * collector and Room1 nodes already write:
 *   {id, ts, kind:"digital", device, label, detail?, duration_s, source_id}
 */

import { categorizeDomain, hostOf } from "./categorize.js";

export class ActivityTracker {
  constructor({
    device = "chrome",
    allowlist = [],
    blocklist = [],
    recordTitles = true,
    recordDomain = true,
    recordDuration = true,
    recordUrl = true,
    now,
  } = {}) {
    this.device = device;
    this.allowlist = new Set(allowlist.map((d) => d.toLowerCase()));
    this.blocklist = new Set(blocklist.map((d) => d.toLowerCase()));
    this.recordTitles = recordTitles;
    this.recordDomain = recordDomain;
    this.recordDuration = recordDuration;
    this.recordUrl = recordUrl;
    this.now = now || (() => Date.now());
    this.active = null; // {tabId, domain, title, url, category, since}
  }

  /** Point the sensor at a tab ({id,url,title}); null/blurred ends the segment.
   *  Incognito tabs are never tracked — they only close the open segment. */
  focus(tab) {
    const stamp = this.now();
    const closed = this._close(stamp);
    if (tab && tab.url && !tab.incognito) {
      const domain = hostOf(tab.url);
      if (domain && this._permitted(domain)) {
        this.active = {
          tabId: tab.id,
          domain,
          title: (tab.title || "").slice(0, 200),
          url: tab.url,
          category: categorizeDomain(domain),
          since: stamp,
        };
      }
    }
    return closed;
  }

  /** Retitle the current segment when a tab's title/URL finishes loading. */
  update(tab) {
    if (!this.active || tab.id !== this.active.tabId) return null;
    const domain = hostOf(tab.url);
    if (domain !== this.active.domain) return this.focus(tab); // navigated
    this.active.title = (tab.title || "").slice(0, 200);
    this.active.url = tab.url;
    return null;
  }

  /** Idle/lock — close the segment without starting a new one. */
  idle() {
    return this._close(this.now());
  }

  /** Force-close whatever is open (browser shutdown, sensor disabled). */
  flush() {
    return this._close(this.now());
  }

  _permitted(domain) {
    // Blocklist wins over allowlist — excluded sites are never recorded.
    for (const denied of this.blocklist) {
      if (domain === denied || domain.endsWith(`.${denied}`)) return false;
    }
    if (this.allowlist.size === 0) return true;
    for (const allowed of this.allowlist) {
      if (domain === allowed || domain.endsWith(`.${allowed}`)) return true;
    }
    return false;
  }

  _close(stamp) {
    if (!this.active) return null;
    const seg = this.active;
    this.active = null;
    const duration = Math.max(1, Math.round((stamp - seg.since) / 1000));
    if (stamp <= seg.since) return null;
    const minute = Math.floor(seg.since / 60_000);
    const label = !this.recordDomain
      ? `browsing — ${seg.category}`
      : this.recordTitles && seg.title
        ? `${seg.domain} — ${seg.title}`.slice(0, 480)
        : seg.domain;
    const obs = {
      id: `chrome:${this.device}:${minute}:${this.recordDomain ? seg.domain : "activity"}`,
      ts: new Date(seg.since).toISOString(),
      kind: "digital",
      device: this.device,
      label,
      source_id: "chrome.active_tab",
      // Local-only fields (stripped before upload): analytics category.
      category: seg.category,
    };
    if (this.recordUrl) obs.detail = seg.url.slice(0, 2000);
    if (this.recordDuration) obs.duration_s = duration;
    return obs;
  }
}

/** Strip local-only fields before an observation leaves the machine. */
export function toWireObservation({ category, ...rest }) {
  return rest;
}
