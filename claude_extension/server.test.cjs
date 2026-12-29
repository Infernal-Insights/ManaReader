'use strict';

const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const http = require('node:http');
const path = require('node:path');
const readline = require('node:readline');
const test = require('node:test');
const manifest = require('./manifest.json');

// Run a real stdio client against the entry point declared in the bundle.
function client(t) {
  const proc = spawn(process.execPath, [path.join(__dirname, manifest.server.entry_point)], {
    windowsHide: true,
  });
  t.after(() => { proc.stdin.end(); proc.kill(); });
  const output = readline.createInterface({ input: proc.stdout })[Symbol.asyncIterator]();
  proc.stderr.on('data', () => assert.fail('Server must not log secrets or prompts'));
  let next = 0;
  return async (method, params, notification = false) => {
    const id = notification ? undefined : ++next;
    proc.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    if (notification) return;
    const answer = JSON.parse((await output.next()).value);
    assert.equal(answer.jsonrpc, '2.0');
    assert.equal(answer.id, id);
    return answer;
  };
}

async function listen(t, listener) {
  for (let port = 49529; port >= 49520; port--) {
    const fake = http.createServer(listener);
    try {
      fake.listen(port, '127.0.0.1');
      await once(fake, 'listening');
      t.after(() => fake.close());
      return port;
    } catch (err) {
      if (err.code !== 'EADDRINUSE') throw err;
    }
  }
  throw new Error('No free Mana Server test port');
}

const init = { protocolVersion: '2025-11-25', clientInfo: { name: 'test', version: '1' }, capabilities: {} };
const [read, submit] = manifest.tools.map(tool => tool.name);
const secret = 'afa0'.repeat(16);
const rows = [{ id: 0, series: '星の漫画', issue: 'Vol. 2.5' }];

test('Exposes only two scoped tools and respects protocol negotiation', { timeout: 5000 }, async t => {
  const rpc = client(t);
  assert.ok((await rpc('tools/list')).error);
  const { result } = await rpc('initialize', { ...init, protocolVersion: '2025-03-26' });
  assert.equal(result.protocolVersion, '2025-03-26');
  assert.equal(result.serverInfo.version, manifest.version);
  assert.deepEqual(result.capabilities, { tools: {} });
  await rpc('notifications/initialized', {}, true);
  const list = await rpc('tools/list');
  assert.deepEqual(list.result.tools.map(tool => tool.name), ['get_manaserver_batch', 'submit_manaserver_suggestions']);
  assert.equal((await rpc('tools/call', { name: 'open_file' })).error.code, -32602);
  assert.equal((await rpc('resources/list')).error.code, -32601);
});

test('Reads only the authorized batch and posts the exact proposals without echoing secrets', { timeout: 5000 }, async t => {
  const rpc = client(t);
  const events = [];
  const prompt = 'Filename: 星の漫画 02.5.cbz';
  const port = await listen(t, async (req, res) => {
    assert.equal(req.headers.authorization, 'Bearer ' + secret);
    events.push(req.method + ' ' + req.url);
    if (req.method === 'GET') {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      return res.end(JSON.stringify({ prompt }));
    }
    assert.equal(req.headers['content-type'], 'application/json');
    const body = [];
    for await (const chunk of req) body.push(chunk);
    assert.deepEqual(JSON.parse(Buffer.concat(body)), rows);
    res.writeHead(204);
    res.end();
  });
  const code = port + '.' + secret;
  await rpc('initialize', init);
  await rpc('tools/call', { name: read, arguments: { code } }, true);
  const batch = await rpc('tools/call', { name: read, arguments: { code } });
  assert.equal(batch.result.isError, false);
  assert.ok(batch.result.content[0].text.includes(prompt));
  assert.ok(!JSON.stringify(batch).includes(secret));
  const sent = await rpc('tools/call', { name: submit, arguments: { code, suggestions: rows } });
  assert.equal(sent.result.isError, false);
  assert.ok(!JSON.stringify(sent).includes(secret));
  assert.deepEqual(events, ['GET /batch', 'POST /suggestions']);
});

test('Invalid codes, extra fields and malformed proposals cause no HTTP traffic', { timeout: 5000 }, async t => {
  const rpc = client(t);
  const port = await listen(t, () => assert.fail('Unexpected HTTP request'));
  const code = port + '.' + secret;
  await rpc('initialize', init);
  for (const bad of ['', 1, null, '80.' + secret, '49530.' + secret, '127.0.0.1:' + code,
                     code + '/file', code.slice(0, -1), code + '\r\nX: true']) {
    const r = await rpc('tools/call', { name: read, arguments: { code: bad } });
    assert.equal(r.result.isError, true);
  }
  const extra = await rpc('tools/call', { name: read, arguments: { code, url: 'https://example.org' } });
  assert.equal(extra.result.isError, true);
  for (const suggestions of [[], [...rows, ...rows], [{ ...rows[0], rename: true }],
      [{ ...rows[0], issue: '\n' }], [{ ...rows[0], id: 12 }], [{ ...rows[0], series: '   ' }]]) {
    const r = await rpc('tools/call', { name: submit, arguments: { code, suggestions } });
    assert.equal(r.result.isError, true);
  }
});

test('Refuses redirects, server errors, non-JSON content and oversized responses', { timeout: 5000 }, async t => {
  const rpc = client(t);
  let attempt = 0;
  const port = await listen(t, (req, res) => {
    assert.equal(req.url, '/batch');
    if (attempt === 0) res.writeHead(302, { Location: '/must-not-follow' });
    if (attempt === 1) res.writeHead(403);
    if (attempt === 2) res.writeHead(200, { 'Content-Type': 'text/html' });
    if (attempt === 3) res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ prompt: secret + 'a'.repeat(attempt === 3 ? 70000 : 0) }));
    attempt++;
  });
  await rpc('initialize', init);
  for (let i = 0; i < 4; i++) {
    const r = await rpc('tools/call', { name: read, arguments: { code: port + '.' + secret } });
    assert.equal(r.result.isError, true);
    assert.ok(!JSON.stringify(r).includes(secret));
  }
  assert.equal(attempt, 4);
});
