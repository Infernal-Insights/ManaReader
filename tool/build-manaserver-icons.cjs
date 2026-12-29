// Run with node tool/build-manaserver-icons.cjs and the same playwright-core
// and MANA_CHROME environment as tool/test-headless-web.cjs.
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require('playwright-core');

const root = path.resolve(__dirname, '..');
const artwork = fs.readFileSync(path.join(root, 'site/assets/manaserver.svg'), 'utf8');
// Frame the entire NAS, including the plug and the shadow, in a square.
const svg = artwork.replace('viewBox="0 0 520 430"', 'viewBox="26 -20 496 496"');
if (svg === artwork) throw new Error('Check the icon framing against the new NAS illustration.');

// A Windows icon is a directory followed by one PNG per display size.
function ico(frames) {
  const header = Buffer.alloc(6 + 16 * frames.length);
  header.writeUInt16LE(1, 2);
  header.writeUInt16LE(frames.length, 4);
  let offset = header.length;
  frames.forEach((png, i) => {
    const entry = 6 + i * 16;
    header[entry] = header[entry + 1] = png.readUInt32BE(16) % 256;
    header.writeUInt16LE(1, entry + 4);
    header.writeUInt16LE(32, entry + 6);
    header.writeUInt32LE(png.length, entry + 8);
    header.writeUInt32LE(offset, entry + 12);
    offset += png.length;
  });
  return Buffer.concat([header, ...frames]);
}

async function build() {
  const browser = await chromium.launch({ executablePath: process.env.MANA_CHROME });
  try {
    const page = await browser.newPage();
    async function render(size) {
      const data = await page.evaluate(async ({ svg, size }) => {
        const image = new Image();
        image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
        await image.decode();
        const canvas = document.createElement('canvas');
        canvas.width = canvas.height = size;
        canvas.getContext('2d').drawImage(image, 0, 0, size, size);
        return canvas.toDataURL().split(',')[1];
      }, { svg, size });
      return Buffer.from(data, 'base64');
    }
    const write = (file, data) => fs.writeFileSync(path.join(root, file), data);
    write('assets/manaserver.svg', svg);
    write('assets/manaserver.png', await render(1024));
    write('site/assets/manaserver.png', await render(256));
    const sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256];
    write('windows/runner/resources/shelf_icon.ico', ico(await Promise.all(sizes.map(render))));
    const mac = 'macos/Runner/Assets.xcassets/ManaServer.imageset';
    write(mac + '/ManaServer.png', await render(18));
    write(mac + '/ManaServer@2x.png', await render(36));
  } finally {
    await browser.close();
  }
}

build().catch(error => { console.error(error); process.exitCode = 1; });
