// Measures the same page, data and size in headless Chrome, to compare with map-check.
//   PLAYWRIGHT=<playwright/index.mjs> node chrome-frames.mjs <resources> <seconds>
import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const { chromium } = await import(process.env.PLAYWRIGHT);
const [resources, seconds] = process.argv.slice(2);
const near = (name) => fileURLToPath(new URL(name, import.meta.url));
const server = spawn('/usr/bin/python3', ['-E', '-s', '-B', near('chrome_server.py'), resources], {
  stdio: ['ignore', 'pipe', 'inherit'],
});
let browser;
try {
  const address = await new Promise((resolve, reject) => {
    createInterface({ input: server.stdout }).once('line', resolve);
    server.once('exit', () => reject(new Error('the server ended')));
  });
  browser = await chromium.launch({
    channel: 'chrome', headless: true,
    args: ['--use-mock-keychain', '--password-store=basic', '--use-angle=metal'],
  });
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  await page.goto(address);
  await page.waitForSelector('canvas');
  await page.waitForTimeout(4000);
  const source = await readFile(near('frames.js'), 'utf8');
  const text = await page.evaluate(`(async (seconds) => {${source}})(${Number(seconds)})`);
  const renderer = await page.evaluate(() => {
    const gl = document.createElement('canvas').getContext('webgl2');
    return gl.getParameter(gl.getExtension('WEBGL_debug_renderer_info').UNMASKED_RENDERER_WEBGL);
  });
  console.log('chrome', browser.version(), renderer);
  console.log('frames', text);
} finally {
  await browser?.close();
  server.kill();
}
