// Chrome identity compat for Google sign-in windows + session requests.
//
// Google's risk engine rejects logins from embedded contexts ("This browser or
// app may not be secure") when the UA is stale or contradicts the client-hint
// headers: a frozen `Chrome/122` UA against a newer Chromium runtime plus the
// stock `sec-ch-ua` (which reports the *Chromium* brand and real version) is a
// fingerprint mismatch. We therefore (a) build the UA from the actual
// `process.versions.chrome` and platform and (b) rewrite the request headers on
// the connector sessions to a coherent Google Chrome fingerprint. Scoped to
// google.com / googleapis / gstatic URLs so nothing else sees the spoofed UA.
import type { Session, WebContents } from 'electron'

const CHROME_VERSION = process.versions.chrome || '142.0.0.0'
const CHROME_MAJOR = CHROME_VERSION.split('.')[0]

const PLATFORM_TOKEN =
  process.platform === 'darwin'
    ? 'Macintosh; Intel Mac OS X 10_15_7'
    : process.platform === 'win32'
      ? 'Windows NT 10.0; Win64; x64'
      : 'X11; Linux x86_64'

const PLATFORM_NAME =
  process.platform === 'darwin' ? 'macOS' : process.platform === 'win32' ? 'Windows' : 'Linux'

/** A genuine desktop Chrome UA, versioned from the actual Chromium runtime. */
export const CHROME_UA =
  `Mozilla/5.0 (${PLATFORM_TOKEN}) AppleWebKit/537.36 ` +
  `(KHTML, like Gecko) Chrome/${CHROME_VERSION} Safari/537.36`

const SEC_CH_UA = `"Not_A Brand";v="8", "Chromium";v="${CHROME_MAJOR}", "Google Chrome";v="${CHROME_MAJOR}"`
const SEC_CH_UA_FULL = `"Not_A Brand";v="8.0.0.0", "Chromium";v="${CHROME_VERSION}", "Google Chrome";v="${CHROME_VERSION}"`

const GOOGLE_URL_FILTER = {
  urls: ['https://*.google.com/*', 'https://*.googleapis.com/*', 'https://*.gstatic.com/*']
}

const CHROME_BRANDS = [
  { brand: 'Not_A Brand', version: '8' },
  { brand: 'Chromium', version: CHROME_MAJOR },
  { brand: 'Google Chrome', version: CHROME_MAJOR }
]
const CHROME_BRANDS_FULL = [
  { brand: 'Not_A Brand', version: '8.0.0.0' },
  { brand: 'Chromium', version: CHROME_VERSION },
  { brand: 'Google Chrome', version: CHROME_VERSION }
]

const hardened = new WeakSet<Session>()

/** Make a connector session present as real Google Chrome to Google properties:
 *  UA + client-hint headers are rewritten in-flight; once per session. */
export function installGoogleSessionHeaders(ses: Session): void {
  if (hardened.has(ses)) return
  hardened.add(ses)
  ses.webRequest.onBeforeSendHeaders(GOOGLE_URL_FILTER, (details, callback) => {
    const headers = { ...details.requestHeaders }
    for (const name of Object.keys(headers)) {
      const lower = name.toLowerCase()
      if (lower === 'user-agent' || lower.startsWith('sec-ch-ua')) delete headers[name]
    }
    headers['User-Agent'] = CHROME_UA
    headers['sec-ch-ua'] = SEC_CH_UA
    headers['sec-ch-ua-mobile'] = '?0'
    headers['sec-ch-ua-platform'] = `"${PLATFORM_NAME}"`
    headers['sec-ch-ua-full-version-list'] = SEC_CH_UA_FULL
    callback({ requestHeaders: headers })
  })
}

/**
 * Make a sign-in window's *JS-side* identity match the headers. Google's
 * stricter check (applied to some accounts — 2FA, Workspace, rapid second
 * sign-ins) reads navigator.userAgentData, which Chromium builds from its own
 * branding, not from the spoofed UA: it still says "Chromium" while the headers
 * now claim "Google Chrome". Emulation.setUserAgentOverride takes
 * userAgentMetadata, letting the brands line up instead of contradicting.
 *
 * Attaches Electron's debugger to the webContents; a no-op if a debugger is
 * already attached (the target then just keeps the header-side fix).
 */
export function installChromeIdentityOnWindow(contents: WebContents): void {
  contents.setUserAgent(CHROME_UA)
  const dbg = contents.debugger
  try {
    if (!dbg.isAttached()) dbg.attach('1.3')
    void dbg.sendCommand('Emulation.setUserAgentOverride', {
      userAgent: CHROME_UA,
      acceptLanguage: 'en-US,en',
      platform: PLATFORM_NAME,
      userAgentMetadata: {
        brands: CHROME_BRANDS,
        fullVersionList: CHROME_BRANDS_FULL,
        platform: PLATFORM_NAME,
        platformVersion: '0',
        architecture: 'x86',
        model: '',
        mobile: false
      }
    })
  } catch {
    /* debugger unavailable — the request-header spoofing still applies */
  }
}
