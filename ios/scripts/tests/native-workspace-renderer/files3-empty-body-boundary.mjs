// Synthetic native replies only: no HTTP, native transport, WebKit, or TLS.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {readFile} from 'node:fs/promises';

const fixture = new URL('../../../Tests/Fixtures/native-workspace-renderer-files-3.mjs', import.meta.url);
const bytes = await readFile(fixture);
assert.equal(bytes.length, 12451, 'files-3 fixture size');
assert.equal(createHash('sha256').update(bytes).digest('hex'),
  'f90bce11241162e18b22b10a0b80a6d55befcb77b162dd300ed0197f3698a81e', 'files-3 fixture hash');
// Import the checked bytes rather than reopening the path after hashing.
const {connectWorkspace, rendererCapability} = await import('data:text/javascript;base64,' + bytes.toString('base64'));
assert.equal(rendererCapability.revision, '20261201-renderer-files-3');

const context = 'synthetic-context';
const limits = {requestBytes:1048576, responseBytes:2097152, chunkBytes:65536, fileBytes:67108864,
  sseFrameBytes:1048576, requestTimeoutMs:30000};
let syntheticReply, requests = 0;
async function invoke(message) {
  if (message.op === 'hello') {
    assert.equal(message.args.routePolicy, 'woow.native-workspace.core.v1.2');
    return {v:1, id:message.id, ok:true, context, result:{protocol:1,
      routePolicy:'woow.native-workspace.core.v1.2', session:{kind:'session', id:context},
      limits, operations:['request','cancel']}};
  }
  assert.equal(message.op, 'request');
  assert.equal(message.args.method, 'GET');
  assert.equal(message.args.path, '/api/inbox');
  requests++;
  return {v:1, id:message.id, ok:true, context, result:syntheticReply};
}

const api = await connectWorkspace(invoke);
let cases = 0;
for (const status of [204, 205, 304]) {
  const headers = status === 304 ? {etag:'"fixture-etag"', 'content-length':'42'} : {};
  const init = status === 304 ? {headers:{'if-none-match':'"fixture-etag"'}} : {};
  syntheticReply = {status, headers, bodyBase64:''};
  const response = await api.fetch('/api/inbox', init);
  assert.equal(response.status, status);
  assert.equal(response.body, null);
  assert.equal((await response.arrayBuffer()).byteLength, 0);
  if (status === 304) {
    assert.equal(response.headers.get('etag'), '"fixture-etag"');
    assert.equal(response.headers.get('content-length'), '42');
  }
  cases++;

  syntheticReply = {status, headers, bodyBase64:'YQ=='};
  await assert.rejects(() => api.fetch('/api/inbox', init), error => error?.code === 'INVALID_RESPONSE');
  cases++;
}
assert.equal(cases, 6);
assert.equal(requests, 6);
console.log(JSON.stringify({cases, scope:'synthetic native replies; no HTTP, native transport, WebKit, or TLS'}));
