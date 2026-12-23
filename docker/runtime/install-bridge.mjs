// Run as the desktop user on a temporary X display before normal Chrome startup.
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';

const destination = process.argv[2];
const existing = existsSync(destination + '/Local State') || existsSync(destination + '/Default');
const profile = existing ? destination : destination + '.setup';
const digest = readFileSync('/opt/opencli/bridge.sha256', 'utf8');
const stamp = profile + '/.openclid-bridge.sha256';
const marker = profile + '/.openclid-installing';
const extension = '/opt/opencli/extension';
const cdp = 'http://127.0.0.1:9223';

function registration() {
  for (const name of ['Preferences', 'Secure Preferences']) {
    const path = profile + '/Default/' + name;
    if (!existsSync(path)) continue;
    const settings = JSON.parse(readFileSync(path)).extensions?.settings ?? {};
    const match = Object.entries(settings).find(([, item]) => item.path === extension);
    if (match) return match;
  }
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

async function reload(evaluate, id) {
  // Use the extensions page's own reload operation. Never toggle an extension on.
  const info = `chrome.developerPrivate.getExtensionInfo(${JSON.stringify(id)})`;
  const version = JSON.parse(readFileSync(extension + '/manifest.json')).version;
  // CDP can attach before navigation to chrome://extensions finishes.
  for (let i = 0; i < 50; i++) {
    if (await evaluate("location.href === 'chrome://extensions/' && !!globalThis.chrome?.developerPrivate")) break;
    await sleep(200);
  }
  const started = await evaluate(`(async () => {
    const item = await ${info};
    if (item.state !== 'ENABLED' || item.location !== 'UNPACKED' ||
        item.path !== ${JSON.stringify(extension)}) return false;
    const error = await chrome.developerPrivate.reload(item.id, {failQuietly: true});
    return !error;
  })()`);
  if (!started) throw new Error('Chrome did not start an OpenCLI reload');

  // The reload promise can resolve while Chrome still reports DISABLED.
  for (let i = 0; i < 50; i++) {
    await sleep(200);
    const ready = await evaluate(`${info}.then(item =>
      item.state === 'ENABLED' && item.version === ${JSON.stringify(version)})`);
    if (!ready) continue;
    const targets = await (await fetch(cdp + '/json/list')).json();
    if (targets.some(t => t.type === 'service_worker' &&
        t.url.startsWith('chrome-extension://' + id + '/'))) return;
  }
  throw new Error('OpenCLI worker did not start after reload');
}

async function configure(idToReload) {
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
      params: {expression, userGesture: true, returnByValue: true, awaitPromise: true}}));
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
    if (idToReload) return await reload(evaluate, idToReload);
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
    if (registration()) return;
    await sleep(500);
  }
  throw new Error('Chrome did not persist the extension');
}

async function prepareProfile(idToReload) {
  const wm = spawn('openbox', ['--sm-disable'], {stdio: 'ignore'});
  const chrome = spawn('/usr/bin/google-chrome', [
    '--no-first-run', '--no-default-browser-check', '--no-sandbox', '--test-type',
    '--disable-gpu', '--password-store=basic', '--ozone-platform=x11', '--lang=en-US',
    '--user-data-dir=' + profile, '--remote-debugging-port=9223', 'about:blank',
  ], {stdio: 'ignore'});
  try {
    await configure(idToReload);
  } finally {
    if (chrome.exitCode === null && chrome.signalCode === null) {
      chrome.kill();
      await once(chrome, 'exit');
    }
    wm.kill();
  }
}

// Only record success after the temporary browser has released the profile.
function recordDigest() {
  writeFileSync(stamp + '.tmp', digest);
  renameSync(stamp + '.tmp', stamp);
}

if (existing) {
  const [id, item] = registration() ?? [];
  if (!id || item.state === 0 || item.disable_reasons?.length) process.exit(0);

  // The profile is exclusive to this container. Remove stale locks before
  // starting Chrome under the new container hostname, as in autostart.
  for (const name of ['SingletonCookie', 'SingletonLock', 'SingletonSocket']) {
    rmSync(profile + '/' + name, {force: true});
  }
  await prepareProfile(id);
  recordDigest();
  console.log('OpenCLI extension reloaded');
} else {
  // Discard only our own interrupted work. Publish the new profile atomically.
  console.log('Preparing the OpenCLI extension for a new Chrome profile');
  if (existsSync(marker)) rmSync(profile, {recursive: true});
  mkdirSync(profile, {mode: 0o700});
  writeFileSync(marker, '');
  try {
    await prepareProfile();
    if (!registration()) throw new Error('Chrome closed without saving the extension');
    recordDigest();
    renameSync(profile, destination);
    rmSync(destination + '/.openclid-installing', {force: true});
    console.log('OpenCLI extension registered');
  } catch (error) {
    rmSync(profile, {recursive: true, force: true});
    throw error;
  }
}
