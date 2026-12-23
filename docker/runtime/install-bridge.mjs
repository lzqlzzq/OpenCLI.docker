// Run as the desktop user on a temporary X display before normal Chrome startup.
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';

// Publish a complete profile in one rename on the same volume. Never overwrite user data.
const destination = process.argv[2];
const profile = destination + '.setup';
const marker = profile + '/.openclid-installing';
const extension = '/opt/opencli/extension';
const cdp = 'http://127.0.0.1:9223';

function registered() {
  for (const name of ['Preferences', 'Secure Preferences']) {
    const path = profile + '/Default/' + name;
    if (!existsSync(path)) continue;
    const settings = JSON.parse(readFileSync(path)).extensions?.settings ?? {};
    if (Object.values(settings).some(item => item.path === extension)) return true;
  }
  return false;
}

function xdo(...args) {
  return execFileSync('xdotool', args, {encoding: 'utf8', timeout: 3000}).trim();
}

async function chooseFolder() {
  for (let i = 0; i < 50; i++) {
    if (/extension directory/i.test(xdo('getactivewindow', 'getwindowname'))) {
      const dialog = xdo('getactivewindow');
      // GTK can start on Recent with the Open button disabled.
      await sleep(700);
      xdo('key', 'alt+Home');
      await sleep(700);
      xdo('key', 'ctrl+l');
      await sleep(500);
      xdo('key', 'ctrl+a');
      xdo('type', '--delay', '60', extension + '/');
      await sleep(500);
      xdo('key', 'Return');
      await sleep(2000);
      if (xdo('getactivewindow') === dialog) {
        // GTK can navigate into the folder without confirming the selection.
        const geometry = xdo('getwindowgeometry', '--shell', dialog);
        const width = Number(geometry.match(/WIDTH=(\d+)/)[1]);
        const height = Number(geometry.match(/HEIGHT=(\d+)/)[1]);
        xdo('mousemove', '--window', dialog, String(width - 50), String(height - 25), 'click', '1');
      }
      return;
    }
    await sleep(200);
  }
  throw new Error('Missing extension directory chooser');
}

async function install() {
  for (let i = 0; i < 75; i++) {
    if (await fetch(cdp + '/json/version').catch(() => null)) break;
    await sleep(200);
  }
  const page = await fetch(cdp + '/json/new?chrome://extensions/', {method: 'PUT'});
  if (!page.ok) throw new Error('Could not open the extensions page');
  const socket = new WebSocket((await page.json()).webSocketDebuggerUrl);
  await once(socket, 'open');
  let id = 0;
  async function evaluate(expression) {
    socket.send(JSON.stringify({id: ++id, method: 'Runtime.evaluate',
      params: {expression, userGesture: true, returnByValue: true}}));
    while (true) {
      const [event] = await once(socket, 'message');
      const reply = JSON.parse(event.data);
      if (reply.id !== id) continue;
      if (reply.error?.message.includes('context')) return false;
      if (reply.error) throw new Error(reply.error.message);
      if (reply.result.exceptionDetails) throw new Error(reply.result.exceptionDetails.exception?.description);
      return reply.result.result.value;
    }
  }

  const toolbar = "document.querySelector('extensions-manager')?.shadowRoot?.querySelector('extensions-toolbar')?.shadowRoot";
  async function click(selector, condition = 'true') {
    for (let i = 0; i < 50; i++) {
      if (await evaluate(`(() => {
        const button = ${toolbar}?.querySelector('${selector}');
        if (!button?.getClientRects().length || button.disabled) return false;
        if (${condition}) button.click();
        return true;
      })()`)) return;
      await sleep(200);
    }
    throw new Error('Missing Chrome control ' + selector);
  }
  try {
    // Chrome initializes the toggle asynchronously. Recheck before loading.
    for (let i = 0; i < 5; i++) {
      await click('#devMode', '!button.checked');
      await sleep(500);
      if (await evaluate(`${toolbar}?.querySelector('#devMode')?.checked`)) break;
    }
    await click('#loadUnpacked');
  } finally {
    socket.close();
  }
  await chooseFolder();
  // Chrome batches writes. Do not release the desktop before the entry is durable.
  for (let i = 0; i < 40; i++) {
    if (registered()) return;
    await sleep(500);
  }
  throw new Error('Chrome did not persist the extension');
}

async function prepareProfile() {
  const wm = spawn('openbox', ['--sm-disable'], {stdio: 'ignore'});
  const chrome = spawn('/usr/bin/google-chrome', [
    '--no-first-run', '--no-default-browser-check', '--no-sandbox', '--test-type',
    '--disable-gpu', '--password-store=basic', '--ozone-platform=x11', '--lang=en-US',
    '--user-data-dir=' + profile, '--remote-debugging-port=9223', 'about:blank',
  ], {stdio: 'ignore'});
  try {
    await install();
  } finally {
    if (chrome.exitCode === null && chrome.signalCode === null) {
      chrome.kill();
      await once(chrome, 'exit');
    }
    wm.kill();
  }
}

// The profile volume is exclusive to this container. Discard only our own
// interrupted work, never an existing desktop profile.
if (existsSync(marker)) rmSync(profile, {recursive: true});
mkdirSync(profile, {mode: 0o700});
writeFileSync(marker, '');
try {
  await prepareProfile();
  if (!registered()) throw new Error('Chrome closed without saving the extension');
  renameSync(profile, destination);
  rmSync(destination + '/.openclid-installing', {force: true});
  console.log('OpenCLI extension registered');
} catch (error) {
  rmSync(profile, {recursive: true, force: true});
  throw error;
}
