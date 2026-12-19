// Screenshots of the page's folder picker (WebApp/js/views/folderpicker.js) on the mock's invented tree: New project and
// New session, light and dark, a desktop's width and a phone's, the home listed and a folder of projects opened.
// Headless Chrome on a profile of its own under --out, with a mock keychain (it never asks the Mac's); nothing installed.
//
//   WebApp/serve.sh 8791 &                 # the mock's page, this machine only (any free port but 8765)
//   node scripts/e2e/folder-picker-shots.cjs --url http://127.0.0.1:8791 --out .build/folder-picker-shots
//
// It waits on what it looks for (the Browse button, the rows), never a fixed time; a console error fails it.
'use strict';
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');
const { Protocol, pause, findChrome, killGroup } = require('./chrome-cdp.cjs');

function argument(name) {
  const at = process.argv.indexOf(name);
  return at >= 0 ? process.argv[at + 1] : null;
}

async function launch(chromePath, out) {
  const profile = path.join(out, `chrome-profile-${process.pid}`);
  fs.mkdirSync(profile, { recursive: true });
  const chrome = spawn(chromePath, ['--headless=new', '--no-sandbox', '--use-mock-keychain', '--password-store=basic', '--remote-debugging-port=0',
    `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check', '--disable-extensions', '--window-size=1500,950', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'], detached: true });
  chrome.stderr.on('data', () => {});
  const portFile = path.join(profile, 'DevToolsActivePort');
  const end = Date.now() + 60000;
  while (!fs.existsSync(portFile) && Date.now() < end) await pause(100);
  if (!fs.existsSync(portFile)) { killGroup(chrome); throw new Error(`Chrome at ${chromePath} didn't open its DevTools port in 60 s`); }
  const [port, browserPath] = fs.readFileSync(portFile, 'utf8').split('\n');
  return {
    endpoint: `ws://127.0.0.1:${port}${browserPath}`,
    async close() {
      const exited = new Promise((resolve) => { if (chrome.exitCode !== null || chrome.signalCode) resolve(); else chrome.once('exit', resolve); });
      killGroup(chrome);
      await exited;
      fs.rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 });
    },
  };
}

const FORMS = [{ name: 'new-project', hash: '#/new' }, { name: 'new-session', hash: '#/sessions/new' }];
const WIDTHS = [{ name: 'desktop', width: 1500, height: 950 }, { name: 'narrow', width: 390, height: 844 }];
// The visible Browse button, the picker it opens, and a row of it by its folder's name.
const BROWSE = `[...document.querySelectorAll('.folder-browse')].find((one) => !one.hidden && one.getClientRects().length)`;
const PICKER = `[...document.querySelectorAll('.folder-picker')].find((one) => !one.hidden)`;
const row = (name) => `[...(${PICKER}?.querySelectorAll('.fp-row') || [])].find((one) => one.querySelector('.fp-name')?.textContent === ${JSON.stringify(name)})`;

async function main() {
  const base = argument('--url');
  const out = path.resolve(argument('--out') || '.build/folder-picker-shots');
  const chromePath = argument('--chrome') || findChrome() || ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium']
    .find((one) => fs.existsSync(one));
  if (!base || !chromePath) throw new Error('usage: folder-picker-shots.cjs --url http://127.0.0.1:PORT [--out DIR] [--chrome PATH] (Chrome is needed)');
  fs.mkdirSync(out, { recursive: true });
  const browser = await launch(chromePath, out);
  const made = [];
  try {
    const protocol = new Protocol(browser.endpoint);
    await protocol.opened;
    for (const theme of ['light', 'dark']) {
      for (const size of WIDTHS) {
        for (const form of FORMS) {
          const page = await protocol.tab(out);
          await page.send('Emulation.setDeviceMetricsOverride', { width: size.width, height: size.height, deviceScaleFactor: 2, mobile: size.width < 500 });
          const label = `${form.name}-${size.name}-${theme}`;
          // serve.sh's server takes a few connections at a time and the page asks for every module at once: a load cut
          // short is asked for again (what arrived is kept by the browser), until the form is drawn.
          await page.send('Page.navigate', { url: `${base}/?still&theme=${theme}${form.hash}` });
          let drawn = false;
          for (let tries = 0; tries < 12 && !drawn; tries += 1) {
            drawn = !!await page.until(`!!(${BROWSE})`, 4000);
            if (!drawn) await page.send('Page.reload');
          }
          if (!drawn) throw new Error(`${label}: no Browse button beside the folder field`);
          page.consoleErrors.length = 0;
          await page.evaluate(`(${BROWSE}).click()`);
          // New session's field holds a folder already, so its picker opens there: up to the home by its breadcrumb.
          if (!await page.until(`!!(${PICKER})?.querySelector('.fp-row')`)) throw new Error(`${label}: the picker listed nothing`);
          // The keyboard is in the list once it is drawn: its arrows, Enter and Backspace work without a Tab.
          if (!await page.until(`document.activeElement?.classList.contains('fp-list')`)) throw new Error(`${label}: the list didn't take the keyboard`);
          await page.evaluate(`[...(${PICKER}).querySelectorAll('button.fp-crumb')].find((one) => one.textContent === '~')?.click()`);
          if (!await page.until(`!!(${row('projects')})`)) throw new Error(`${label}: the home wasn't listed`);
          await page.evaluate(`(${PICKER}).scrollIntoView({ block: 'center' })`);
          await page.shot(`${label}-home`);
          await page.evaluate(`(${row('projects')}).click()`);
          if (!await page.until(`!!(${row('example-site')})`)) throw new Error(`${label}: projects wasn't listed`);
          await page.evaluate(`(${PICKER}).scrollIntoView({ block: 'center' })`);
          await page.shot(`${label}-projects`);
          made.push(`${label}-home.png`, `${label}-projects.png`);
          if (page.consoleErrors.length) throw new Error(`${label}: the page logged ${page.consoleErrors.join(' | ')}`);
        }
      }
    }
  } finally {
    await browser.close();
  }
  console.log(`${made.length} screenshots in ${out}:\n${made.join('\n')}`);
}

main().then(() => process.exit(0), (error) => { console.error(String(error.message || error)); process.exit(1); });
