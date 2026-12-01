// Synthetic line protocol: the Swift test owns transport, staging, and credentials.
import assert from 'node:assert/strict';
import {createInterface} from 'node:readline';
import {pathToFileURL} from 'node:url';

const send = value => process.stdout.write(JSON.stringify(value) + '\n');
const timer = setTimeout(() => { send({kind:'done',ok:false,stage:'timeout'}); process.exit(1); }, 45000);
let pending, stage = 'startup';
const lines=createInterface({input:process.stdin});
lines.on('line', line => {
  if (!pending || line.length > 131072) process.exit(2);
  try { const reply=JSON.parse(line), resolve=pending; pending=undefined; resolve(reply); }
  catch { process.exit(2); }
});
const context='fixture-context-1';
const limits={requestBytes:1048576,responseBytes:2097152,chunkBytes:65536,fileBytes:67108864,sseFrameBytes:1048576,requestTimeoutMs:30000};
async function invoke(message) {
  if(message.op==='hello') return {v:1,id:message.id,ok:true,context,result:{protocol:1,
    routePolicy:'woow.native-workspace.core.v1.2',session:{kind:'session',id:context},limits,
    operations:['request','cancel','download.open','download.read','transfer.cancel']}};
  if(pending) throw new Error('unexpected concurrency');
  return await new Promise(resolve => { pending=resolve; send({kind:'invoke',message}); });
}

try {
  const modulePath=process.argv[2], revision=process.argv[3]; if(!modulePath || !revision) throw new Error('missing fixture');
  const {connectWorkspace,rendererCapability}=await import(pathToFileURL(modulePath).href);
  assert.equal(rendererCapability.revision,revision);
  const api=await connectWorkspace(invoke);
  stage='open';
  const file=await api.download({threadId:'thread-1',messageId:'message_1',reference:'fixture.csv'});
  const expected=new TextEncoder().encode('id,name\r\n1,渥屋\r\n');
  assert.equal(file.filename,'報表.csv');
  assert.equal(file.byteCount,expected.length);
  assert.equal(file.contentType,'text/csv; charset=utf-8');
  stage='read';
  const part=await file.read();
  assert.equal(part.sequence,0); assert.equal(part.eof,true);
  assert.deepEqual([...part.bytes],[...expected]);
  stage='close'; await file.close();
  stage='forbidden';
  await assert.rejects(() => api.download({threadId:'thread-1',messageId:'message_1',reference:'denied.csv'}),
    e => e?.code==='DOWNLOAD_REFUSED' && e?.httpStatus===403);
  stage='complete'; clearTimeout(timer);
  send({kind:'done',ok:true,stage});
  lines.close(); process.stdin.pause();
} catch {
  clearTimeout(timer); send({kind:'done',ok:false,stage}); process.exitCode=1; lines.close(); process.stdin.pause();
}
