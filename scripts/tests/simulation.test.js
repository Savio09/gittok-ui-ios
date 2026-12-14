// Real loopback HTTP, including the exact copied backend payloads. No packages or credentials.
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const net = require('node:net');
let child, base;
const fixtures = path.resolve(__dirname, '../../Tests/GitTokCoreTests/Fixtures');
before(async () => {
  const socket = net.createServer();
  await new Promise(resolve => socket.listen(0, '127.0.0.1', resolve));
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  base = `http://127.0.0.1:${port}/gittok`;
  child = spawn(process.execPath, [path.resolve(__dirname, '../../postman/mocks/gittok/default.js')], {
    env: { PATH: process.env.PATH, PORT: String(port), GITTOK_TEST_PORT: String(port), GITTOK_DIRECT_ROUTING: '1' },
    stdio: ['ignore', 'ignore', 'inherit']
  });
  for (let attempt = 0; attempt < 100; attempt++) {
    if (child.exitCode !== null) throw new Error('Simulation exited before readiness');
    try { if ((await fetch(`${base}/healthz`)).ok) return; } catch {}
    await new Promise(resolve => setTimeout(resolve, 25));
  }
  throw new Error('Simulation did not start');
});
after(async () => {
  if (child && child.exitCode === null) {
    child.kill('SIGTERM');
    await new Promise(resolve => child.once('exit', resolve));
  }
});
test('captured source bodies are the canonical Swift fixture bytes decoded as JSON', async () => {
  for (const [slug, name] of [['cli/cli', 'preview.inferred.json'], ['pocketbase/pocketbase', 'pocketbase__pocketbase.preview.json'], ['charmbracelet/glow', 'charmbracelet__glow.preview.json'], ['rack/rack', 'rack__rack.preview.json']]) {
    const response = await fetch(`${base}/v1/repos/${slug}/preview`);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), JSON.parse(readFileSync(path.join(fixtures, name))));
  }
  const feed = await fetch(`${base}/captured/v1/feed`);
  assert.deepEqual(await feed.json(), JSON.parse(readFileSync(path.join(fixtures, 'feed.captured.json'))));
});
test('faults, unsupported routes and malformed payloads remain explicit', async () => {
  assert.equal((await fetch(`${base}/unavailable/v1/feed`)).status, 503);
  assert.equal(await (await fetch(`${base}/malformed/v1/feed`)).text(), '{broken');
  assert.deepEqual(await (await fetch(`${base}/empty/v1/feed`)).json(), { items: [] });
  assert.equal((await fetch(`${base}/undefined`)).status, 501);
  assert.equal((await fetch(`${base}/v1/feed`, { method: 'POST' })).status, 501);
});
test('search retry and cursor state stays separate from discovery', async () => {
  assert.equal((await fetch(`${base}/v1/repos/search?q=retry-isolation`)).status, 503);
  const results = await (await fetch(`${base}/v1/repos/search?q=retry-isolation`)).json();
  assert.equal(results.items[0].slug, 'example/unlisted-project');
  const second = await (await fetch(`${base}/v1/repos/search?q=retry-isolation&cursor=${results.next_cursor}`)).json();
  assert.equal(second.items.length, 2);
  const feed = await (await fetch(`${base}/v1/feed`)).json();
  assert.equal(feed.items.some(item => item.slug === 'example/unlisted-project'), false);
});
test('long search presentation fixture stays isolated and opens matching metadata', async () => {
  const slug = 'accessibility-fixture/long-repository-name-for-keyboard-and-large-text-navigation';
  const response = await fetch(`${base}/v1/repos/search?q=accessibility-long-result`);
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.items.length, 1);
  assert.equal(result.items[0].slug, slug);
  assert.equal(result.items[0].language, 'TypeScript');
  assert.equal(result.next_cursor, undefined);
  const previewResponse = await fetch(`${base}/v1/repos/${slug}/preview`);
  assert.equal(previewResponse.status, 200);
  const preview = await previewResponse.json();
  assert.equal(preview.slug, slug);
  assert.equal(preview.description, result.items[0].description);
  assert.equal(preview.sections[0].title, 'Long search result opened');
  assert.deepEqual(preview.sections[0].claims, []);
  assert.equal(preview.sections[0].media, undefined);
  const ordinary = await (await fetch(`${base}/v1/repos/search?q=unlisted`)).json();
  assert.equal(ordinary.items[0].slug, 'example/unlisted-project');
  assert.equal(ordinary.items.some(item => item.slug === slug), false);
  const feed = await (await fetch(`${base}/v1/feed`)).json();
  assert.equal(feed.items.some(item => item.slug === slug), false);
});
test('walkthrough jobs progress through the scripted protocol only', async () => {
  const start = await fetch(`${base}/visual-walkthrough/v1/repos/example/row-report/walkthrough`, { method: 'POST' });
  assert.equal(start.status, 202);
  const queued = await start.json();
  const poll = `${base}/visual-walkthrough/v1/walkthroughs/${queued.id}`;
  assert.equal((await (await fetch(poll)).json()).state, 'writing');
  const ready = await (await fetch(poll)).json();
  assert.equal(ready.state, 'ready');
  assert.equal(ready.preview.sections[0].evidence_mode, 'not_executed');
  assert.equal(ready.preview.sections[0].storyboard.version, 1);
});

test('source context survives the source-to-ready HTTP transition unchanged', async () => {
  const read = name => JSON.parse(readFileSync(path.join(fixtures, name)));
  const source = read('context-source-report.json');
  const expected = read('context-walkthrough-selected.json');
  const endpoint = `${base}/source-context`;
  assert.deepEqual((await (await fetch(`${endpoint}/v1/feed`)).json()).items, [source]);
  assert.deepEqual(await (await fetch(`${endpoint}/v1/repos/${source.slug}/preview`)).json(), source);
  const response = await fetch(`${endpoint}/v1/repos/${source.slug}/walkthrough`, {method: 'POST'});
  assert.equal(response.status, 202);
  const queued = await response.json();
  const poll = `${endpoint}/v1/walkthroughs/${queued.id}`;
  assert.equal((await (await fetch(poll)).json()).state, 'writing');
  const ready = await (await fetch(poll)).json();
  assert.equal(ready.state, 'ready');
  assert.deepEqual(ready.preview, expected);
  assert.equal(ready.preview.source_context.metadata_observed_at, '2026-11-01T11:59:59Z');
  assert.equal(ready.preview.sections.length, 3);
});

test('isolated owner fixture proves exact response bytes and counts keyed receipt-only recovery', async () => {
  const crypto = require('node:crypto');
  const run = crypto.randomUUID();
  const actionKey = crypto.randomUUID();
  const endpoint = `${base}/owner/${run}/paused`;
  assert.equal((await fetch(`${endpoint}/v1/feed`)).status, 200);
  const response = await fetch(`${endpoint}/v1/repos/cli/cli/walkthrough`, {
    method: 'POST', headers: { 'Authorization': 'Bearer offline-session-fixture', 'Idempotency-Key': actionKey }, body: '{}'
  });
  assert.equal(response.status, 200);
  const bytes = Buffer.from(await response.arrayBuffer());
  assert.equal(response.headers.get('GitTok-Receipt-SHA256'), crypto.createHash('sha256').update(bytes).digest('hex'));
  const receipt = JSON.parse(bytes);
  assert.equal(receipt.state, 'failed');
  assert.equal((await fetch(`${endpoint}/v1/walkthroughs/${receipt.id}`, { headers: { Authorization: 'Bearer offline-session-fixture' } })).status, 200);
  const metrics = await (await fetch(`${endpoint}/fixture/metrics`)).json();
  assert.equal(metrics.posts, 1); assert.equal(metrics.gets, 1);
  assert.deepEqual(metrics.keys, [actionKey]);
  const other = `${base}/owner/${crypto.randomUUID()}/paused`;
  assert.equal((await (await fetch(`${other}/fixture/metrics`)).json()).posts, 0);
  assert.equal((await fetch(`${other}/v1/repos/cli/cli/walkthrough`, { method: 'POST' })).status, 401);
  assert.equal(await (await fetch(`${base}/malformed/v1/feed`)).text(), '{broken');
});

test('existing narrative UI fixtures use the isolated keyed capability without changing story bytes', async () => {
  const crypto = require('node:crypto');
  for (const mode of ['walkthrough', 'visual-walkthrough', 'source-context']) {
    const endpoint = `${base}/owner/${crypto.randomUUID()}/${mode}`;
    const source = (await (await fetch(`${endpoint}/v1/feed`)).json()).items[0];
    const path = `${endpoint}/v1/repos/${source.slug}/walkthrough`;
    assert.equal((await fetch(path, {method: 'POST'})).status, 401);
    const headers = {Authorization: 'Bearer offline-session-fixture', 'Idempotency-Key': crypto.randomUUID()};
    const start = await fetch(path, {method: 'POST', headers});
    assert.equal(start.status, 202);
    const receipt = await start.json(), poll = `${endpoint}/v1/walkthroughs/${receipt.id}`;
    assert.equal((await (await fetch(poll, {headers})).json()).state, 'writing');
    const response = await fetch(poll, {headers}), bytes = Buffer.from(await response.arrayBuffer());
    assert.equal(response.headers.get('GitTok-Receipt-SHA256'), crypto.createHash('sha256').update(bytes).digest('hex'));
    assert.equal(JSON.parse(bytes).state, 'ready');
    assert.equal(JSON.parse(bytes).preview.slug, source.slug);
  }
});

// Synthetic rows exercise presentation only; canonical rows remain exact copied bodies.
test('source presentation matrix stays source-only and preserves canonical payloads', async () => {
  for (const [mode, slug, kind, canonical] of [
    ['p2-library', 'example/library', 'library', null],
    ['p2-backend', 'example/backend', 'backend', null],
    ['p2-frontend', 'owner/project', 'frontend', 'context-source-report.json'],
    ['p2-partial', 'any/repo', 'other', 'preview.partial.json']
  ]) {
    const endpoint = `${base}/${mode}`;
    const source = await (await fetch(`${endpoint}/v1/repos/${slug}/preview`)).json();
    assert.equal(source.kind, kind);
    assert.equal(source.presentation, undefined);
    assert.equal(source.evidence_mode, 'not_executed');
    assert.deepEqual((await (await fetch(`${endpoint}/v1/feed`)).json()).items, [source]);
    if (canonical) assert.deepEqual(source, JSON.parse(readFileSync(path.join(fixtures, canonical))));
    else {
      assert.equal(source.description, '');
      assert.equal(source.sections.some(section => section.kind === 'setup'), false);
      assert.match(source.sections.at(-1).body, /hand-authored presentation fixture/);
      assert.equal(source.sections.flatMap(section => section.claims || []).some(claim => claim.source.ref === 'README.md'), false);
    }
    assert.equal((await fetch(`${endpoint}/v1/repos/${slug}/walkthrough`, {method: 'POST'})).status, 501);
  }
});

test('profile ordering inputs are synthetic, paginated and distinct from detail', async () => {
  const first = await (await fetch(`${base}/profile-policy/v1/feed`)).json();
  assert.deepEqual(first.items.map(item => item.language), ['Go','Rust','Zig','C#','Objective-C','Svelte']);
  const next = await (await fetch(`${base}/profile-policy/v1/feed?cursor=${first.next_cursor}`)).json();
  assert.deepEqual(next.items.map(item => item.github_id), [906]);
  const detail = await (await fetch(`${base}/profile-policy/v1/repos/profile/project-0/preview`)).json();
  assert.equal(first.items[0].language, 'Go'); assert.equal(detail.language, 'Rust');
  assert.equal(detail.github_id, first.items[0].github_id);
  assert.equal((await fetch(`${base}/profile-policy/v1/repos/profile/project-0/walkthrough`, {method:'POST'})).status, 501);
});

test('synthetic Check advice has distinct exact completion proof and never creates another action', async () => {
  const crypto = require('node:crypto');
  const endpoint = `${base}/owner/${crypto.randomUUID()}/identity-mismatch`;
  const headers = { Authorization: 'Bearer offline-session-fixture', 'Idempotency-Key': crypto.randomUUID() };
  const old = await (await fetch(`${endpoint}/v1/repos/cli/cli/walkthrough`, {method:'POST',headers,body:'{}'})).json();
  assert.match(old.id,/^[0-9a-f]{32}$/);
  const response = await fetch(`${endpoint}/v1/walkthroughs/${old.id}/successor-advice`, {method:'POST',headers,body:JSON.stringify({expected_github_id:43})});
  const bytes=Buffer.from(await response.arrayBuffer()), advice=JSON.parse(bytes);
  assert.equal(response.status,200); assert.equal(response.headers.get('GitTok-Action-Advice-SHA256'),crypto.createHash('sha256').update(bytes).digest('hex'));
  assert.equal(advice.predecessor.id,old.id); assert.equal(advice.expected_github_id,43); assert.equal(advice.predecessor.durable_state,'failed');
  assert.equal(advice.predecessor.retry_until,'2020-01-01T00:00:00.000Z'); // Native canonical milliseconds, matching producer format.
  const metrics=await(await fetch(`${endpoint}/fixture/metrics`)).json();
  assert.equal(metrics.advice,1); assert.equal(metrics.posts,1); assert.equal(metrics.gets,0); assert.equal(metrics.keys.length,1);
});

test('existing-child fixture requires the exact successor body and retains the original child key', async () => {
  const crypto=require('node:crypto'), endpoint=`${base}/owner/${crypto.randomUUID()}/existing-child`;
  const parentKey=crypto.randomUUID(), childKey=crypto.randomUUID();
  const post=(key,body)=>fetch(`${endpoint}/v1/repos/cli/cli/walkthrough`,{method:'POST',headers:{Authorization:'Bearer offline-session-fixture','Idempotency-Key':key},body:JSON.stringify(body)});
  const parent=await(await post(parentKey,{})).json(); assert.match(parent.id,/^[0-9a-f]{32}$/);
  const body={request_version:2,predecessor_receipt_id:parent.id,expected_github_id:43};
  assert.equal((await post(childKey,{...body,expected_github_id:42})).status,409);
  assert.equal((await post(childKey,{...body,extra:true})).status,409);
  assert.equal((await post(parentKey,body)).status,409);
  const child=await(await post(childKey,body)).json(); assert.equal(child.state,'ready');assert.equal(child.preview.github_id,43);
  const observed=await(await fetch(`${endpoint}/v1/walkthroughs/${child.id}`,{headers:{Authorization:'Bearer offline-session-fixture'}})).json();
  assert.equal(observed.id,child.id);assert.equal(observed.preview.github_id,43);
  const metrics=await(await fetch(`${endpoint}/fixture/metrics`)).json();
  assert.equal(metrics.posts,2);assert.equal(metrics.childPosts,1);assert.equal(metrics.gets,1);
  assert.deepEqual(metrics.keys,[parentKey,childKey]);assert.deepEqual(metrics.childBody,body);
});

test('held source GET releases as503 after paid-ready without changing receipt or other runs', async t => {
  const crypto = require('node:crypto');
  const endpoint = `${base}/owner/${crypto.randomUUID()}/paid-withdrawal`;
  const key = crypto.randomUUID(), headers = { Authorization: 'Bearer offline-session-fixture', 'Idempotency-Key': key };
  const created = await fetch(`${endpoint}/v1/repos/cli/cli/walkthrough`, { method: 'POST', headers, body: '{}' });
  assert.equal(created.status, 200);
  const receipt = await created.json(); assert.equal(receipt.state, 'ready');
  assert.equal((await fetch(`${endpoint}/fixture/hold-source`, { method: 'POST' })).status, 200);
  const cancellation = new AbortController(); t.after(() => cancellation.abort());
  let completed = false;
  const pending = fetch(`${endpoint}/v1/repos/cli/cli/preview`, { signal: cancellation.signal }).then(response => { completed = true; return response; });
  pending.catch(() => {});
  const deadline = Date.now() + 3000;
  let count;
  do {
    count = await (await fetch(`${endpoint}/fixture/metrics`)).json();
    if (count.sources === 1) break;
    await new Promise(resolve => setTimeout(resolve, 10));
  } while (Date.now() < deadline);
  assert.equal(count.sources, 1); assert.equal(completed, false);
  const ready = await fetch(`${endpoint}/v1/walkthroughs/${receipt.id}`, { headers });
  assert.equal(ready.status, 200); assert.equal((await ready.json()).state, 'ready');
  assert.equal(completed, false);
  const release = await fetch(`${endpoint}/fixture/release-source-transient`, { method: 'POST' });
  assert.equal(release.status, 200); assert.deepEqual(await release.json(), { released: 1 });
  const failed = await pending; assert.equal(failed.status, 503);
  assert.deepEqual(await failed.json(), { error: 'Explicit source return status fixture.' });
  const final = await (await fetch(`${endpoint}/fixture/metrics`)).json();
  assert.equal(final.sources, 1); assert.equal(final.posts, 1); assert.equal(final.gets, 1); assert.deepEqual(final.keys, [key]);
  const other = `${base}/owner/${crypto.randomUUID()}/paid-withdrawal`;
  assert.equal((await fetch(`${other}/v1/repos/cli/cli/preview`)).status, 200);
});
