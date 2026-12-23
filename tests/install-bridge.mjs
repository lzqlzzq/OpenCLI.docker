// CI only. Follow the unpacked-extension UI in a disposable Chrome profile.
import { once } from 'node:events';
import { setTimeout as sleep } from 'node:timers/promises';

const page = await fetch('http://127.0.0.1:9222/json/new?chrome://extensions/', {method: 'PUT'});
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
await click('#devMode', '!button.checked');
await sleep(500);
await click('#loadUnpacked');
socket.close();
