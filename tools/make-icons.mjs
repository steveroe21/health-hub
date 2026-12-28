// Renders the flexed-arm app icon (img/icon-arm.svg) at 1024px. Run tools/build.py afterwards to make the sizes.
import { chromium } from 'playwright-core';
import fs from 'fs';
const svg = fs.readFileSync(new URL('../img/icon-arm.svg', import.meta.url), 'utf8');
// maskable: Android crops to a circle, so shrink the arm towards the middle (the upper arm still runs off the left edge)
const maskable = svg.replace('<g id="arm">', '<g id="arm" transform="translate(130 154) scale(.7)">');
if (maskable === svg) throw new Error('icon-arm.svg: <g id="arm"> not found');
const browser = await chromium.launch({ executablePath: process.env.CHROME || '/usr/bin/google-chrome', args: ['--no-sandbox'] });
const page = await browser.newPage({ viewport: { width: 1024, height: 1024 } });
for (const [name, art] of [['icon-src', svg], ['icon-maskable-src', maskable]]) {
  await page.setContent(`<style>html,body{margin:0}svg{display:block;width:1024px;height:1024px}</style>${art}`);
  await page.screenshot({ path: new URL(`../img/${name}.png`, import.meta.url).pathname });
}
await browser.close();
console.log('icons rendered');
