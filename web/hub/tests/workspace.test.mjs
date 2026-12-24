import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseState, parseTimeline, parseTasks, pendingTurn, stepKey, edgeRequest } from '../lib/thoth-workspace.ts';

test('workspace accepts real gateway shape and rejects malformed state', () => {
  const state = {presence:'available', turns:[{turn_id:'abc', source:'desktop', question:'Hi', answer:'', status:'queued'}], active:['abc']};
  assert.deepEqual(parseState(state), state);
  for (const bad of [null, {}, { ...state, turns: [null] }, {...state, active: 42}])
    assert.throws(() => parseState(bad), /Unsupported/);
});
test('timeline verifies nested observation arrays before rendering', () => {
  const timeline = {minutes:[{minute:'2026-12-21T09:00:00Z', status:'observed', observation_count:1, observations:[{id:'a',kind:'motion',device:'room1',label:'occupied'}]}], reports:[],truncated:false};
  assert.deepEqual(parseTimeline(timeline), timeline);
  assert.throws(() => parseTimeline({...timeline, minutes:[{...timeline.minutes[0], observations:null}]}), /Unsupported/);
});
test('task graph requires steps and dependency arrays', () => {
  const tasks = [{id:'a',title:'Mark',status:'waiting',steps:[{id:'review',title:'Review',status:'waiting',kind:'approve',needs:[]}]}];
  assert.deepEqual(parseTasks({tasks}), tasks);
  assert.throws(() => parseTasks({tasks:[{...tasks[0],steps:[{...tasks[0].steps[0],needs:null}]}]}), /Unsupported/);
  assert.throws(() => parseTasks({tasks:null}), /Unsupported/);
});
test('task answer drafts are isolated by task and step, even with delimiters', () => {
  assert.notEqual(stepKey('a','review'), stepKey('b','review'));
  assert.notEqual(stepKey('a:b','c'), stepKey('a','b:c'));
});
test('assistant retry reuses turn ID until the text changes', () => {
  let serial = 0; const newId = () => String(++serial);
  const first = pendingTurn(null, 'Hello', newId);
  assert.equal(pendingTurn(first, 'Hello', newId), first);
  assert.notEqual(pendingTurn(first, 'Different', newId).id, first.id);
});
test('gateway requests include no-store, bearer token and cancellation', async t => {
  const controller = new AbortController();
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    assert.equal(url, '/api/brain/thoth/state');
    assert.equal(init.cache, 'no-store');
    assert.equal(init.headers.Authorization, 'Bearer token');
    controller.abort();
    assert.equal(init.signal.aborted, true);
    return new Response(JSON.stringify({ok:true}));
  });
  assert.deepEqual(await edgeRequest('thoth/state', 'token', {signal:controller.signal}), {ok:true});
});
test('auth and gateway errors never return fabricated data', async t => {
  const mock = t.mock.method(globalThis, 'fetch', async () => new Response(null, {status:403}));
  await assert.rejects(edgeRequest('thoth/state','token'), /not authorized/);
  mock.mock.mockImplementation(async () => new Response(null, {status:503}));
  await assert.rejects(edgeRequest('thoth/state','token'), /gateway unavailable/);
});
