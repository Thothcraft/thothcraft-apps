// Never store account data, API responses, or authenticated HTML in CacheStorage.
// Only Next's content-hashed assets may be reused across user sessions.
const PREFIX = 'thoth-portal-';
const CACHE = PREFIX + 'static-v3';
self.addEventListener('install', (event) => event.waitUntil(self.skipWaiting()));
self.addEventListener('activate', (event) => event.waitUntil((async () => {
  const keys = await caches.keys();
  await Promise.all(keys.filter(key => key.startsWith(PREFIX) && key !== CACHE).map(key => caches.delete(key)));
  await self.clients.claim();
})()));
self.addEventListener('message', (event) => {
  if (event.data === 'CLEAR_PRIVATE_CACHE') {
    event.waitUntil(caches.keys().then(keys => Promise.all(
      keys.filter(key => key.startsWith(PREFIX) && key !== CACHE).map(key => caches.delete(key)))));
  }
});
self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET' || request.mode === 'navigate') return;
  const url = new URL(request.url);
  if (url.origin !== location.origin || !url.pathname.startsWith('/_next/static/') || url.search) return;
  // Fetch without cookies and never cache an authenticated or redirected response.
  const anonymous = new Request(request.url, { credentials: 'omit' });
  const response = (async () => {
    const cache = await caches.open(CACHE);
    const hit = await cache.match(anonymous);
    if (hit) return hit;
    const fresh = await fetch(anonymous);
    const policy = fresh.headers.get('Cache-Control') || '';
    if (fresh.ok && !fresh.redirected && /\bimmutable\b/i.test(policy) &&
        !/\b(?:private|no-store|no-cache)\b/i.test(policy)) {
      // Await the write so activation/logout cannot race an untracked write.
      try { await cache.put(anonymous, fresh.clone()); } catch { /* quota/storage unavailable */ }
    }
    return fresh;
  })();
  event.respondWith(response);
});
