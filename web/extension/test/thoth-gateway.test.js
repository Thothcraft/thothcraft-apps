import test from 'node:test';
import assert from 'node:assert/strict';
import { EdgeBrainClient } from '../src/lib/edge-client.js';

test('personal Thoth uses stable turn ID and source; private browser stays named', async () => {
  const calls = [];
  const client = new EdgeBrainClient('https://brain.example', {
    fetchImpl: async (url, options) => {
      calls.push([url, options]);
      return new Response('{}', {status: 200});
    }
  });
  await client.thoth('token', 'Hello', 'stable-1', undefined, 'browser:1');
  await client.thothEvents('token', 44);
  await client.messages('token');
  assert.deepEqual(JSON.parse(calls[0][1].body), {
    turn_id: 'stable-1', source: 'browser:1', thread_id: 'main', text: 'Hello',
  });
  assert.equal(calls[0][1].redirect, 'error');
  assert.equal(calls[0][1].headers.Authorization, 'Bearer token');
  assert.equal(new URL(calls[1][0]).searchParams.get('after'), '44');
  assert.equal(new URL(calls[2][0]).searchParams.get('chat_session_id'), 'browser');
});

test('persistent research is a separately authorized observation', async () => {
  let body, url;
  const client = new EdgeBrainClient('https://brain.example', {
    fetchImpl: async (path, options) => {
      url = path;
      body = JSON.parse(options.body);
      return new Response('{}', {status: 200});
    },
  });
  await client.shareForResearch('token', 'localization', 'evidence-1');
  assert.ok(url.endsWith('/v1/thoth/observations'));
  assert.equal(body.id, 'evidence-1');
  assert.equal(body.significant, true);
});
