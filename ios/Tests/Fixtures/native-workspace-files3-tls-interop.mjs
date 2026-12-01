// Synthetic line protocol: Swift owns TLS, credentials and the real transfer store.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {createInterface} from 'node:readline';
import {pathToFileURL} from 'node:url';

const send = value => process.stdout.write(JSON.stringify(value) + '\n');
const timer = setTimeout(() => { send({kind:'done',ok:false,stage:'timeout'}); process.exit(1); }, 45000);
let pending, stage = 'startup';
const lines = createInterface({input: process.stdin});
lines.on('line', line => {
  if (!pending || line.length > 131072) process.exit(2);
  try { const reply = JSON.parse(line), resolve = pending; pending = undefined; resolve(reply); }
  catch { process.exit(2); }
});
const context = 'fixture-context-1';
const limits = {requestBytes:1048576,responseBytes:2097152,chunkBytes:65536,fileBytes:67108864,sseFrameBytes:1048576,requestTimeoutMs:30000};
async function invoke(message) {
  if (message.op === 'hello') return {v:1,id:message.id,ok:true,context,result:{protocol:1,
    routePolicy:'woow.native-workspace.core.v1.2',session:{kind:'session',id:context},limits,
    operations:['request','cancel','download.open','download.read','transfer.cancel']}};
  if (pending) throw new Error('unexpected concurrency');
  return await new Promise(resolve => { pending = resolve; send({kind:'invoke',message}); });
}
try {
  const modulePath = process.argv[2]; if (!modulePath) throw new Error('missing fixture');
  const {connectWorkspace,rendererCapability} = await import(pathToFileURL(modulePath).href);
  assert.equal(rendererCapability.revision, '20261201-renderer-files-3');
  const api = await connectWorkspace(invoke);
  stage = 'open';
  const file = await api.download({threadId:'thread-1',messageId:'message_1',reference:'fixture.bin'});
  assert.equal(file.filename,'fixture.bin');
  assert.equal(file.contentType,'application/octet-stream');
  assert.equal(file.byteCount,65792);
  stage = 'read';
  const first = await file.read(), second = await file.read();
  assert.equal(first.sequence,0); assert.equal(first.eof,false); assert.equal(first.bytes.length,65536);
  assert.equal(second.sequence,1); assert.equal(second.eof,true); assert.equal(second.bytes.length,256);
  const hash = createHash('sha256').update(first.bytes).update(second.bytes).digest('hex');
  assert.equal(hash,'120c518a83325c66464701a6ee080302f332bc768ea3f60473b209f1bfb091df');
  stage = 'close'; await file.close();
  stage = 'forbidden';
  await assert.rejects(() => api.download({threadId:'thread-1',messageId:'message_1',reference:'denied.bin'}),
    e => e?.code === 'DOWNLOAD_REFUSED' && e?.httpStatus === 403);
  stage = 'complete'; clearTimeout(timer); send({kind:'done',ok:true,stage}); lines.close(); process.stdin.pause();
} catch {
  clearTimeout(timer); send({kind:'done',ok:false,stage}); process.exitCode=1; lines.close(); process.stdin.pause();
}
