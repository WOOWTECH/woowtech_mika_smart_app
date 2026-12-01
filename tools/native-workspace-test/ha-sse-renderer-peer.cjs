'use strict';
// Synthetic process-pipe peer. Both renderer and message adapter are evaluated unchanged.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const readline = require('node:readline');
const vm = require('node:vm');
const { TextEncoder, TextDecoder } = require('node:util');
const [bundlePath, messagePath, context] = process.argv.slice(2);
const sha = text => crypto.createHash('sha256').update(text).digest('hex');
const bundle = fs.readFileSync(bundlePath);
const message = fs.readFileSync(messagePath);
assert.equal(bundle.length, 28607);
assert.equal(sha(bundle), '4b659fd624d05fe78ca29f90ba9007a99e0729a79439e2122e828612569fdefc');
assert.equal(message.length, 9380);
assert.equal(sha(message), '0d8ce4edf6c4e9b61cea20f2bf933011fa2dac6eeb6fffe74274ae31121e36fc');
const realm = { crypto: { randomUUID: () => '12345678-1234-1234-1234-123456789abc' },
  TextEncoder, TextDecoder, URL, Request, Response, Headers, EventTarget, Event, MessageEvent,
  btoa, atob, setTimeout, clearTimeout, location: new URL('https://fixture.example/'),
  addEventListener() {} };
vm.createContext(realm);
vm.runInContext(message.toString('utf8'), realm, { filename: 'message-invoke.js' });
vm.runInContext(bundle.toString('utf8'), realm, { filename: 'bootstrap-iife.js' });
const send = object => process.stdout.write(JSON.stringify(object) + '\n');
const controls = new Map(); let nextControl = 0;
function control(action, data) {
  const id = ++nextControl;
  send({ kind: 'control', id, action, data });
  return new Promise((resolve, reject) => controls.set(id, { resolve, reject }));
}
const sent = []; const nativeReplies = []; let currentReadCaller; let currentReadWire; let cancelReply;
const port = { onmessage: null, postMessage(text) {
  const envelope = JSON.parse(text); sent.push(envelope);
  if (envelope.op === 'events.read') currentReadWire = envelope.id;
  send({ kind: 'wire', envelope });
} };
const bridge = realm.WorkspaceMessageCandidate.createMessageInvoke(port, { realm });
const invoke = envelope => {
  if (envelope.op === 'events.read') currentReadCaller = envelope.id;
  const result = bridge.invoke(envelope);
  if (envelope.op === 'cancel') cancelReply = result;
  return result;
};
const input = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
input.on('line', line => {
  try {
    const msg = JSON.parse(line);
    if (msg.kind === 'reply') { nativeReplies.push(JSON.parse(msg.text)); port.onmessage?.({ data: msg.text }); }
    else if (msg.kind === 'ack') {
      const pending = controls.get(msg.id); assert.ok(pending); controls.delete(msg.id);
      if (msg.ok) pending.resolve(msg.value); else pending.reject(Error('native fixture control failed'));
    } else throw Error('unknown native fixture message');
  } catch (error) { fail(error); }
});
let failed = false;
function fail(error) {
  if (failed) return;
  failed = true;
  send({ kind: 'failure', message: String(error?.stack || error) });
  bridge.freeze(); input.close(); process.exitCode = 1;
}
async function waitFor(predicate) {
  const deadline = Date.now() + 5000;
  while (!predicate()) {
    if (Date.now() > deadline) throw Error('fixture condition timed out');
    await new Promise(resolve => setTimeout(resolve, 5));
  }
}
async function main() {
  const boot = await realm.WorkspaceBootstrapCandidate.bootstrapNativeWorkspace({ invoke, realm, loadApp: async () => 'synthetic' });
  assert.equal(boot.result, 'synthetic');
  // Exercise the fixed bootstrap's EventSource facade, including its since cursor.
  const first = new realm.EventSource('/api/events?screens=off&frames=thread&window=1&since=seed_0');
  const opened = new Promise((resolve, reject) => { first.onopen = resolve; first.onerror = () => reject(Error('first EventSource failed')); });
  const received = new Promise(resolve => { first.onmessage = resolve; });
  await opened;
  await waitFor(() => nativeReplies.some(reply => reply.ok && reply.result?.timedOut === true && reply.result?.sequence === 0));
  await control('feed', { stream: 0, text: 'id: cursor_1\r\ndata: first\r\n\r\n' });
  const part = await received;
  assert.equal(part.data, 'first');
  assert.equal(part.lastEventId, 'cursor_1');
  first.close();
  await waitFor(() => sent.some(x => x.op === 'events.close'));
  const firstClose = sent.find(x => x.op === 'events.close').id;
  await waitFor(() => nativeReplies.some(reply => reply.id === firstClose && reply.ok));
  await waitFor(() => sent.filter(x => x.op === 'events.read').every(request => nativeReplies.some(reply => reply.id === request.id)));
  // The fixed facade closes on EOF/error; reconnection is explicitly requested by its caller.
  const second = await boot.client.events(part.lastEventId);
  assert.equal(second.cursor, 'cursor_1');
  await control('feed', { stream: 1, text: 'id: cursor_2\ndata: second\n\n' });
  const next = await second.read(1000);
  assert.equal(next.events.length, 1);
  assert.equal(next.events[0].data, 'second');
  assert.equal(next.events[0].lastEventId, 'cursor_2');
  assert.equal(second.cursor, 'cursor_2');

  await control('hold');
  await control('feed', { stream: 1, text: 'id: cursor_late\ndata: late\n\n' });
  currentReadCaller = undefined; currentReadWire = undefined;
  const pending = second.read(1000).then(() => ({ resolved: true }), error => ({ code: error.code }));
  await waitFor(() => currentReadCaller && currentReadWire);
  const oldWire = currentReadWire;
  await control('await-read-post');
  // The fixed renderer freezes its pending read and emits its own cancel operation.
  boot.client.freeze();
  await waitFor(() => cancelReply);
  // Cancellation now awaits asynchronous close; release the synthetic main queue only
  // after native admission has marked the old ticket as cancelling.
  await control('await-cancel-handoff');
  await control('release');
  const cancel = await cancelReply;
  assert.equal(cancel.ok, true); assert.equal(cancel.result.cancelled, true);
  assert.equal((await pending).code, 'SESSION_ENDED');
  await waitFor(() => nativeReplies.some(reply => reply.id === oldWire && reply.error?.code === 'CANCELLED'));
  // A native reply arriving after the cancelled terminal must not revive that Promise.
  port.onmessage({ data: JSON.stringify({ v: 1, id: oldWire, context, ok: true, result: {
    stream: 'synthetic', sequence: 1, bytesBase64: '', eof: false, timedOut: true
  } }) });
  assert.equal((await pending).code, 'SESSION_ENDED');
  boot.retire(); bridge.freeze();
  send({ kind: 'done', oldWire, checks: ['timeout-sequence', 'cursor', 'reconnect', 'cancel', 'late-reply'] });
  input.close();
  setTimeout(() => process.exit(0), 10);
}
main().catch(fail);
