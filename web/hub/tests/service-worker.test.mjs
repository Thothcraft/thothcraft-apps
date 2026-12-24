import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const source = readFileSync(new URL('../public/sw.js', import.meta.url), 'utf8');
const origin = 'https://hub.example.test';
const STATIC = origin + '/_next/static/chunks/app-123.js';

function worker(fetcher = async () => new Response('asset', {headers: {'cache-control': 'public, max-age=31536000, immutable'}})) {
  const listeners = new Map();
  const buckets = new Map([['thoth-portal-v2', new Map()], ['unrelated', new Map()]]);
  const requests = [];
  let claimed = false;
  const caches = {
    keys: async () => [...buckets.keys()],
    delete: async key => buckets.delete(key),
    open: async key => {
      if (!buckets.has(key)) buckets.set(key, new Map());
      const b = buckets.get(key);
      return {
        match: async request => b.get(request.url)?.clone(),
        put: async (request, response) => b.set(request.url, response),
      };
    },
  };
  vm.runInNewContext(source, {
    URL, Request, caches, location: {origin},
    fetch: request => { requests.push(request); return fetcher(request); },
    self: {addEventListener: (name, handler) => listeners.set(name, handler), skipWaiting: async () => {}, clients: {claim: async () => {claimed = true;}}},
  });
  function dispatch(name, data = {}) {
    let promise;
    listeners.get(name)({...data, waitUntil: p => {promise = p;}, respondWith: p => {promise = p;}});
    return promise;
  }
  return {dispatch, buckets, requests, claimed: () => claimed};
}

test('activation purges all old portal data but preserves unrelated caches', async () => {
  const w = worker();
  w.buckets.get('thoth-portal-v2').set(origin + '/api/data/minutes', new Response('former owner private data'));
  await w.dispatch('activate');
  assert.equal(w.buckets.has('thoth-portal-v2'), false);
  assert.equal(w.buckets.has('unrelated'), true);
  assert.equal(w.claimed(), true);
});

test('private requests, navigation, cross-origin and mutations bypass CacheStorage entirely', () => {
  const w = worker();
  for (const request of [
    {url: origin + '/api/data/minutes', method: 'GET'},
    {url: origin + '/device/1', method: 'GET'},
    {url: origin + '/api/brain/thoth/state', method: 'GET'},
    {url: origin + '/home', method: 'GET', mode: 'navigate'},
    {url: 'https://other.example.test/_next/static/secret.js', method: 'GET'},
    {url: STATIC, method: 'POST'},
    {url: STATIC + '?private=1', method: 'GET'},
  ]) assert.equal(w.dispatch('fetch', {request}), undefined);
  assert.equal(w.requests.length, 0);
  assert.equal(w.buckets.has('thoth-portal-static-v3'), false);
});

test('immutable assets are fetched anonymously and reused without network', async () => {
  const w = worker();
  const request = new Request(STATIC, {headers: {Authorization: 'Bearer private'}});
  assert.equal(await (await w.dispatch('fetch', {request})).text(), 'asset');
  assert.equal(await (await w.dispatch('fetch', {request})).text(), 'asset');
  assert.equal(w.requests.length, 1);
  assert.equal(w.requests[0].credentials, 'omit');
  assert.equal(w.requests[0].headers.get('Authorization'), null);
});

for (const [name, headers, status] of [
  ['private', {'cache-control': 'private, immutable'}, 200],
  ['no-store', {'cache-control': 'no-store, immutable'}, 200],
  ['not immutable', {'cache-control': 'public'}, 200],
  ['server error', {'cache-control': 'public, immutable'}, 503],
]) {
  test(name + ' response is not stored', async () => {
    const w = worker(async () => new Response('response', {headers, status}));
    const request = new Request(STATIC);
    await w.dispatch('fetch', {request});
    await w.dispatch('fetch', {request});
    assert.equal(w.requests.length, 2);
    assert.equal(w.buckets.get('thoth-portal-static-v3').size, 0);
  });
}
test('offline cache miss rejects rather than serving a previous session HTML or API', async () => {
  const w = worker(async () => {throw new Error('offline');});
  const request = new Request(STATIC);
  await assert.rejects(w.dispatch('fetch', {request}), /offline/);
});
