'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { TextEncoder } = require('node:util');

async function main() {
  const script = fs.readFileSync(path.join(__dirname, '../../app/src/androidTest/assets/message-invoke.js'), 'utf8');
  const realm = { crypto: { randomUUID: () => '12345678-1234-1234-1234-123456789abc' }, TextEncoder, setTimeout, clearTimeout };
  vm.createContext(realm);
  vm.runInContext(script, realm);
  const sent = [];
  const port = { postMessage(text) { sent.push(JSON.parse(text)); }, onmessage: null };
  const bridge = realm.WorkspaceMessageCandidate.createMessageInvoke(port, { realm });
  const context = 'opaque_context';
  const invoke = (id, op, args = {}, options) => bridge.invoke({ v: 1, id, op, context, args }, options);
  const hello = bridge.invoke({ v: 1, id: 'hello', op: 'hello', args: { rendererProtocol: 1, routePolicy: 'woow.native-workspace.core.v1.2' } });
  port.onmessage({ data: JSON.stringify({ v: 1, id: sent[0].id, context, ok: true, result: {
    protocol: 1, routePolicy: 'woow.native-workspace.core.v1.2', session: { kind: 'session', id: context },
    operations: ['request', 'cancel', 'events.read', 'download.open', 'upload.finish', 'events.close'],
    limits: { requestBytes: 1048576, responseBytes: 2097152, chunkBytes: 65536, fileBytes: 67108864, sseFrameBytes: 1048576, requestTimeoutMs: 30000 }
  } }) });
  await hello;
  const controller = new AbortController();
  const pending = [invoke('read', 'events.read', {}, { signal: controller.signal }), invoke('download', 'download.open'),
    invoke('upload', 'upload.finish'), invoke('control', 'events.close')];
  const observed = pending.map(p => p.then(() => 'resolved', e => e.code));
  const original = Object.fromEntries(sent.slice(1).map(x => [x.op, x.id]));
  const explicit = invoke('cancel-upload', 'cancel', { requestId: 'upload' });
  const explicitWire = sent.at(-1);
  assert.equal(explicitWire.args.requestId, original['upload.finish']);
  port.onmessage({ data: JSON.stringify({ v: 1, id: explicitWire.id, context, ok: true, result: { cancelled: true } }) });
  assert.equal((await explicit).result.cancelled, true);
  controller.abort();
  assert.equal(sent.at(-1).op, 'cancel');
  assert.equal(sent.at(-1).args.requestId, original['events.read']);
  bridge.freeze();
  const cleanup = sent.filter(x => x.op === 'cancel');
  assert.deepEqual(cleanup.map(x => x.args.requestId).sort(), [original['events.read'], original['download.open'], original['upload.finish']].sort());
  assert.ok(cleanup.every(x => x.context === context && x.id !== x.args.requestId));
  assert.deepEqual(await Promise.all(observed), ['CANCELLED', 'SESSION_ENDED', 'SESSION_ENDED', 'SESSION_ENDED']);
  assert.equal(port.onmessage, null);

  const sent2 = [];
  const port2 = { postMessage(text) { sent2.push(JSON.parse(text)); }, onmessage: null };
  const bridge2 = realm.WorkspaceMessageCandidate.createMessageInvoke(port2, { realm });
  const hello2 = bridge2.invoke({ v: 1, id: 'hello', op: 'hello', args: { rendererProtocol: 1, routePolicy: 'woow.native-workspace.core.v1.2' } });
  port2.onmessage({ data: JSON.stringify({ v: 1, id: sent2[0].id, context, ok: true, result: {
    protocol: 1, routePolicy: 'woow.native-workspace.core.v1.2', session: { kind: 'session', id: context },
    operations: ['request', 'cancel'],
    limits: { requestBytes: 1048576, responseBytes: 2097152, chunkBytes: 65536, fileBytes: 67108864, sseFrameBytes: 1048576, requestTimeoutMs: 30000 }
  } }) });
  await hello2;
  const expired = bridge2.invoke({ v: 1, id: 'expired', op: 'request', context, args: {} });
  const other = bridge2.invoke({ v: 1, id: 'other', op: 'request', context, args: {} }).then(() => 'resolved', e => e.code);
  port2.onmessage({ data: JSON.stringify({ v: 1, id: sent2[1].id, context, ok: false, error: { code: 'SESSION_ENDED', retryable: false, httpStatus: 401 } }) });
  const expiredError = (await expired).error;
  assert.equal(expiredError.code, 'SESSION_ENDED');
  assert.equal(expiredError.httpStatus, 401);
  assert.equal(await other, 'SESSION_ENDED');
  assert.equal(port2.onmessage, null);
  await assert.rejects(bridge2.invoke({ v: 1, id: 'next', op: 'request', context, args: {} }), { code: 'SESSION_ENDED' });
  // A synchronous native late reply while cancel is sent must not win the abort race.
  const sent3 = [];
  const port3 = { onmessage: null, postMessage(text) {
    const message = JSON.parse(text); sent3.push(message);
    if (message.op === 'cancel') this.onmessage({ data: JSON.stringify({ v: 1, id: message.args.requestId, context, ok: true, result: {} }) });
  } };
  const bridge3 = realm.WorkspaceMessageCandidate.createMessageInvoke(port3, { realm });
  const hello3 = bridge3.invoke({ v: 1, id: 'hello', op: 'hello', args: { rendererProtocol: 1, routePolicy: 'woow.native-workspace.core.v1.2' } });
  port3.onmessage({ data: JSON.stringify({ v: 1, id: sent3[0].id, context, ok: true, result: {
    protocol: 1, routePolicy: 'woow.native-workspace.core.v1.2', session: { kind: 'session', id: context },
    operations: ['request', 'cancel'],
    limits: { requestBytes: 1048576, responseBytes: 2097152, chunkBytes: 65536, fileBytes: 67108864, sseFrameBytes: 1048576, requestTimeoutMs: 30000 }
  } }) });
  await hello3;
  const controller3 = new AbortController();
  const aborted = bridge3.invoke({ v: 1, id: 'race', context, op: 'request', args: {} }, { signal: controller3.signal });
  controller3.abort();
  await assert.rejects(aborted, { code: 'CANCELLED' });
  assert.equal(sent3.filter(x => x.op === 'cancel').length, 1);
  bridge3.freeze();
  const timers = new Map(); let nextTimer = 0;
  const timedRealm = { crypto: { randomUUID: () => '22345678-1234-1234-1234-123456789abc' }, TextEncoder,
    setTimeout(fn) { const id = ++nextTimer; timers.set(id, fn); return id; }, clearTimeout(id) { timers.delete(id); } };
  vm.createContext(timedRealm); vm.runInContext(script, timedRealm);
  const timedSent = [];
  const timedPort = { postMessage(text) { timedSent.push(JSON.parse(text)); }, onmessage: null };
  const timedBridge = timedRealm.WorkspaceMessageCandidate.createMessageInvoke(timedPort, { realm: timedRealm, timeoutMs: 100 });
  const timedHello = timedBridge.invoke({ v: 1, id: 'hello', op: 'hello', args: { rendererProtocol: 1, routePolicy: 'woow.native-workspace.core.v1.2' } });
  timedPort.onmessage({ data: JSON.stringify({ v: 1, id: timedSent[0].id, context, ok: true, result: {
    protocol: 1, routePolicy: 'woow.native-workspace.core.v1.2', session: { kind: 'session', id: context }, operations: ['request', 'cancel'],
    limits: { requestBytes: 1048576, responseBytes: 2097152, chunkBytes: 65536, fileBytes: 67108864, sseFrameBytes: 1048576, requestTimeoutMs: 30000 }
  } }) });
  await timedHello;
  const timed = timedBridge.invoke({ v: 1, id: 'timed', op: 'request', context, args: {} });
  const timedWire = timedSent.at(-1).id;
  assert.equal(timers.size, 1); timers.values().next().value();
  await assert.rejects(timed, { code: 'NETWORK_FAILURE' });
  assert.equal(timedSent.at(-1).op, 'cancel'); assert.equal(timedSent.at(-1).args.requestId, timedWire);
  timedBridge.freeze();
  console.log('adapter wire: cancel/freeze cleanup, session retirement, synchronous abort race, timeout cancel');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
