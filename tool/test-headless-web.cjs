// Driven by the server's isolated browser_check.dart. Requires playwright-core and jsqr.
const jsQR = require('jsqr');
const { chromium } = require('playwright-core');
const fs = require('node:fs');
const https = require('node:https');
const assert = require('node:assert/strict');
const request = JSON.parse(fs.readFileSync(0, 'utf8'));
const shots = process.env.MANA_WEB_SHOTS;
const attempt = (proof = {}) =>
  new Promise((resolve, reject) => {
    const req = https.request(
      request.reader + '/pair',
      { method: 'POST', rejectUnauthorized: false },
      (res) => {
        res.resume();
        resolve(res.statusCode);
      },
    );
    req.on('error', reject);
    req.end(JSON.stringify({ cert: request.cert, ...proof }));
  });

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.MANA_CHROME });
  const errors = [];
  const page = await browser.newPage({
    ignoreHTTPSErrors: true,
    viewport: { width: 1400, height: 880 },
  });
  page.setDefaultTimeout(7000);
  page.on('pageerror', (e) => errors.push(e.message));
  page.on('console', (message) => {
    if (message.type() === 'error') errors.push(message.text());
  });
  const action = (key, value) =>
    page
      .locator('[data-do="' + key + '"]' + (value ? '[data-value="' + value + '"]' : ''))
      .first()
      .click();
  const tab = (key) => action('tab', key);
  const visible = async (selector) => page.locator(selector).first().waitFor({ state: 'visible' });
  const check = async (name) => {
    await page.evaluate(() => document.fonts.ready);
    const overflow = await page.evaluate(() =>
      Math.max(
        document.documentElement.scrollWidth - innerWidth,
        ...[...document.querySelectorAll('dialog[open],nav')].map(
          (el) => el.scrollWidth - el.clientWidth,
        ),
      ),
    );
    assert.ok(overflow <= 1, name + ' has horizontal overflow of ' + overflow);
    if (shots)
      await page.screenshot({
        path: shots + '/' + name + '.png',
        animations: 'disabled',
        mask: [page.locator('#qr,.paircode')],
      });
  };
  try {
    await page.goto(request.url);
    assert.equal(await page.title(), 'Mana Server');
    assert.match(await page.locator('#signin code').textContent(), /exec manaserver \/manaserver login/);
    await check('login');
    await page.fill('#code', request.code);
    await page.click('#signin button');
    await visible('.book img');
    await check('library');
    assert.equal(await page.locator('.book').count(), 2);
    assert.equal(await page.getByText('Cedar.txt').count(), 0);
    await page.fill('#query', 'Birch');
    await page.setViewportSize({ width: 768, height: 1024 });
    await action('mode', 'series');
    await visible('[data-do=series] img');
    assert.equal(await page.locator('.book').count(), 1);
    assert.equal(await page.locator('.book small').textContent(), '2 books');
    await action('series');
    await visible('[data-do=details]');
    assert.deepEqual(await page.locator('.name').allTextContents(), [
      'Birch & Ash v2.cbz',
      'Birch & Ash v10.cbz',
    ]);
    await action('details');
    await visible('[data-do=locate]');
    await action('close');
    await tab('connections');
    await page.getByText('Connected · No models installed', { exact: true }).waitFor();
    await action('ollama');
    await check('connections');
    await action('connect', 'webdav');
    await page.fill('dialog [name=address]', 'https://dav.example.org/archive/');
    await page.fill('dialog [name=username]', 'reader');
    await page.fill('dialog [name=password]', 'test-only');
    await page.click('dialog [type=submit]');
    await visible('dialog [data-do=import]');
    await visible('[data-do=browse][data-value=webdav]');
    await action('close');
    await tab('library');
    await visible('[data-do=allSeries]');
    await action('allSeries');
    assert.equal(await page.inputValue('#query'), 'Birch');
    await action('mode', 'books');
    await tab('folders');
    await action('newFolder');
    await page.fill('dialog [name=name]', 'Travel');
    assert.equal(await page.isChecked('dialog [value=private]'), true);
    await check('new-folder');
    await page.click('dialog [type=submit]');
    await visible('[data-value="private-downloads/Travel"]');
    await action('folder');
    await action('folder', 'books');
    await check('folders');
    await action('editFolder', 'books/Stories');
    await check('access');
    await page.check('[value=private][type=radio]');
    await page.click('dialog [type=submit]');
    await visible('.row .pill.private');
    await action('editFolder', 'books/Stories');
    await page.check('input[value=public]');
    await page.click('dialog [type=submit]');
    await visible('[data-do=publish]');
    await action('close');
    await tab('library');
    await visible('.empty');
    await action('clear');
    await action('scope', 'private');
    await visible('.book');
    assert.equal(await page.locator('.book').count(), 3);
    await tab('connections');
    await action('browse', 'webdav');
    await visible('#remoteQuery');
    await page.fill('#remoteQuery', 'v2');
    assert.equal(await page.locator('[name=remoteChoice]:visible').count(), 1);
    await page.check('[name=remoteChoice]:visible');
    await action('close');
    await tab('folders');
    await tab('connections');
    await action('browse', 'webdav');
    await visible('#remoteQuery');
    assert.equal(await page.inputValue('#remoteQuery'), 'v2');
    await page.fill('#remoteQuery', '');
    await page.check('[name=remoteChoice]:not(:checked)');
    await check('selection');
    await action('importSelection');
    await page.selectOption('dialog select', 'private-downloads/Travel');
    await check('import');
    await page.click('dialog [type=submit]');
    await visible('#imports progress');
    await check('progress');
    await tab('devices');
    await visible('[data-do=pair]');
    await tab('connections');
    await page.getByText('2 of 2 saved').waitFor({ state: 'visible' });
    await action('stopImport');
    await action('browse', 'webdav');
    await action('disconnect');
    await visible('[data-do=connect][data-value=webdav]');
    await tab('library');
    await visible('.book:nth-child(5)');
    await visible('[title="Journal.txt"]');
    await action('scope', 'public');
    await visible('.empty');
    await tab('devices');
    await action('askOpen');
    await visible('[data-do=enablePairing]');
    await action('close');
    await visible('[data-do=pair]');
    await action('askOpen');
    await action('enablePairing');
    await visible('[data-do=closePairing]');
    assert.equal(await page.locator('[data-do=pair]').count(), 0);
    await check('open-pairing');
    await page.setViewportSize({ width: 320, height: 740 });
    await check('open-pairing-phone');
    await action('closePairing');
    await visible('[data-do=pair]');
    await page.setViewportSize({ width: 1024, height: 768 });
    await action('pair');
    await visible('canvas');
    await check('pair');
    const manual = attempt();
    await visible('dialog .paircode');
    const cancelled = page.waitForResponse((response) => response.url().endsWith('/api/cancel'));
    await action('close');
    await cancelled;
    assert.equal(await manual, 403);
    await action('pair');
    await visible('#qr');
    // Decode the actual canvas. Keep the invitation out of images, logs and files.
    const { pixels, width } = await page.locator('#qr').evaluate((canvas) => {
      const n = canvas.width;
      const bytes = canvas.getContext('2d').getImageData(0, 0, n, n).data;
      let encoded = '';
      for (let i = 0; i < bytes.length; i += 4096) {
        encoded += String.fromCharCode(...bytes.subarray(i, i + 4096));
      }
      return { pixels: btoa(encoded), width: n };
    });
    const code = jsQR(new Uint8ClampedArray(Buffer.from(pixels, 'base64')), width, width);
    if (!code || !code.data.startsWith('manashelf://pair?')) throw new Error('Unreadable QR code');
    const query = new URL(code.data).searchParams;
    assert.equal(query.get('identity'), request.pin);
    assert.equal(query.get('address'), '192.168.1.10:' + new URL(request.reader).port);
    const number = query.get('number');
    assert.ok(/^\d{32}$/.test(number));
    const approval = attempt({ number, name: 'Tablet' });
    await visible('[data-task=approve]');
    assert.equal(await page.inputValue('[name=name]'), 'Tablet');
    await page.fill('[name=name]', 'Office tablet');
    await page.click('dialog [type=submit]');
    assert.equal(await approval, 200);
    await visible('#content .row');
    await action('editDevice');
    await page.check('[name=private]');
    await page.check('[name=privateFolder][value="private-downloads/Travel"]');
    await check('private-permission');
    await page.click('dialog [type=submit]');
    await visible('.pill.private');
    await action('editDevice');
    assert.equal(await page.isChecked('[name=privateFolder][value="private-downloads/Travel"]'), true);
    assert.equal(await page.isChecked('[name=privateFolder][value="private-downloads"]'), false);
    await action('close');
    await action('link');
    await visible('dialog .paircode');
    const browserCode = await page.locator('dialog .paircode').textContent();
    const tablet = await browser.newPage({
      ignoreHTTPSErrors: true,
      viewport: { width: 768, height: 1024 },
      hasTouch: true,
    });
    await tablet.goto(request.url);
    await tablet.fill('#code', browserCode);
    await tablet.click('#signin button');
    await tablet.waitForSelector('#app');
    await tablet.click('[data-do=scope][data-value=private]');
    await tablet.waitForSelector('[data-do=series] img');
    assert.equal(await tablet.locator('.book').count(), 3);
    await visible('[data-do=askEnd]');
    await check('devices-tablet');
    await action('askEnd');
    await action('endBrowser');
    await page.locator('[data-do=askEnd]').waitFor({ state: 'detached' });
    await tablet.click('nav [data-value=devices]');
    await tablet.waitForSelector('#gate', { timeout: 6000 });
    await tablet.close();
    for (const width of [1024, 600, 390, 320]) {
      await page.setViewportSize({ width, height: 760 });
      await check('devices-' + width);
      await tab('folders');
      await check('folders-' + width);
      await tab('connections');
      await check('connections-' + width);
      await tab('library');
      await action('mode', 'series');
      await action('scope', 'private');
      await visible('.book img');
      await check('series-' + width);
      await tab('devices');
    }
    await action('editDevice');
    await action('forget');
    await action('remove');
    await visible('.empty');
    await action('logout');
    await visible('#gate');
    assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0);
    assert.deepEqual(errors, []);
    console.log(
      'Browser checks passed for library, series, folder permissions, private batch imports, QR pairing, session revocation and logout.',
    );
  } catch (e) {
    console.error(
      'Browser check failed',
      e.stack,
      errors,
      await page
        .locator('.error')
        .allTextContents()
        .catch(() => []),
    );
    process.exitCode = 1;
  } finally {
    await browser.close();
  }
})().catch((e) => {
  console.error(e.message);
  process.exitCode = 1;
});
