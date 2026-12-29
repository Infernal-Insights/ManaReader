// Exercise the deployed static scripts without requesting browser information or a network.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { Script } = require('node:vm');
const { test } = require('node:test');

const script = (file) => new Script(readFileSync(join(__dirname, '../site', file), 'utf8'));
const platform = script('download/platform.js');
const redirect = script('windows/redirect.js');

function match(navigator) {
  const marked = [];
  const document = {
    getElementById(id) {
      const label = { hidden: true };
      return {
        classList: { add(name) { marked.push({ id, name, label }); } },
        querySelector(selector) {
          assert.equal(selector, '.detected');
          return label;
        },
      };
    },
  };
  platform.runInNewContext({ document, navigator });
  for (const { name, label } of marked) {
    assert.equal(name, 'matched');
    assert.equal(label.hidden, false);
  }
  return marked.map(entry => entry.id);
}

test('Highlights a single desktop platform and offers Docker on Linux', () => {
  assert.deepEqual(match({ userAgentData: { platform: 'Windows' } }), ['windows']);
  assert.deepEqual(match({ platform: 'Win32', maxTouchPoints: 10 }), ['windows']);
  assert.deepEqual(match({ userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' }), ['windows']);
  assert.deepEqual(match({ userAgentData: { platform: 'macOS' } }), ['macos']);
  assert.deepEqual(match({ platform: 'MacIntel' }), ['macos']);
  assert.deepEqual(match({ userAgent: 'Mozilla/5.0 (X11; Linux x86_64)' }), ['docker']);
  assert.deepEqual(match({ userAgentData: { platform: 'Linux' } }), ['docker']);
});

test('Mobile, tablet and unknown browsers keep all options neutral', () => {
  for (const device of [
    { platform: 'MacIntel', maxTouchPoints: 5, userAgent: 'Mozilla/5.0 (Macintosh)' },
    { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 17 like Mac OS X)' },
    { platform: 'Linux armv8l', userAgent: 'Mozilla/5.0 (Linux; Android 14)' },
    { platform: 'Linux x86_64', userAgent: 'Mozilla/5.0 (X11; CrOS x86_64)' },
    { platform: 'Linux', userAgent: 'Silk/123.0' },
    { userAgentData: { mobile: true, platform: 'Linux' } },
    {},
  ]) assert.deepEqual(match(device), []);
});

test('Old Windows bookmarks target the download page or the original help topic', () => {
  for (const hash of ['', '#download', '#unknown', '#//example.com']) {
    let target;
    redirect.runInNewContext({ location: { hash, replace(url) { target = url; } } });
    assert.equal(target, '../download/');
  }
  const guide = readFileSync(join(__dirname, '../site/support/windows/index.html'), 'utf8');
  for (const [, topic] of guide.matchAll(/ id="([a-z-]+)"/g)) {
    if (topic === 'main') continue;
    const hash = '#' + topic;
    let target;
    redirect.runInNewContext({ location: { hash, replace(url) { target = url; } } });
    assert.equal(target, '../support/windows/' + hash);
  }
});
