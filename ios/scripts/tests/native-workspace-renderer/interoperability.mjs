import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {createInterface} from 'node:readline';

const fixtures={
 'review-1':['../../../Tests/Fixtures/native-workspace-renderer-review-1.mjs','20261201-renderer-review-1'],
 'files-2':['../../../Tests/Fixtures/native-workspace-renderer-files-2.mjs','20261201-renderer-files-2'],
 'files-3':['../../../Tests/Fixtures/native-workspace-renderer-files-3.mjs','20261201-renderer-files-3'],
};
const fixture=fixtures[process.argv[3] ?? 'review-1'];
if(!fixture)throw new Error('unknown renderer fixture');
const {connectWorkspace,rendererCapability}=await import(fixture[0]);
assert.equal(rendererCapability.revision,fixture[1]);

// hello/profile and safe session projection are synthetic. Swift's real policy
// decides route, headers, JSON body, and whether session projection is required.
const binary=process.argv[2];
if(!binary) throw new Error('missing Swift probe path');
const proc=spawn(binary,[],{stdio:['pipe','pipe','inherit']});
const waiting=[];let exited=false;
const closed=new Promise(resolve=>proc.once('close',(code,signal)=>resolve({code,signal})));
proc.on('error',e=>{exited=true;while(waiting.length) waiting.shift().reject(e);});
proc.on('exit',()=>{exited=true;while(waiting.length) waiting.shift().reject(new Error('probe exited'));});
createInterface({input:proc.stdout}).on('line',line=>{
 const waiter=waiting.shift();if(!waiter)return;
 try{waiter.resolve(JSON.parse(line));}catch(e){waiter.reject(e);}
});
function checkSwift(message){
 return new Promise((resolve,reject)=>{
  if(exited)return reject(new Error('probe exited'));
  waiting.push({resolve,reject});
  proc.stdin.write(JSON.stringify(message)+'\n',error=>{if(error){const i=waiting.findIndex(w=>w.resolve===resolve);if(i>=0)waiting.splice(i,1);reject(error);}});
 });
}
const context='7a765d74-b96a-4c98-a6c4-3efa2b341e99';
const limits={requestBytes:1048576,responseBytes:2097152,chunkBytes:65536,fileBytes:67108864,sseFrameBytes:1048576,requestTimeoutMs:30000};
const observations=[];
async function invoke(message){
 if(message.op==='hello')return {v:1,id:message.id,ok:true,context,result:{protocol:1,routePolicy:'woow.native-workspace.core.v1.2',session:{kind:'session',id:context},limits,operations:['request','cancel']}};
 if(message.op!=='request')return {v:1,id:message.id,ok:false,context,error:{code:'UNSUPPORTED_OPERATION'}};
 const checked=await checkSwift(message.args);observations.push({path:message.args.path,checked});
 if(!checked.ok)return {v:1,id:message.id,ok:false,context,error:{code:checked.error}};
 return {v:1,id:message.id,ok:true,context,result:{status:200,headers:{'content-type':'application/json'},bodyBase64:checked.bodyBase64}};
}
let completed=false,caseCount=0;
async function check(name, fn){
 try{await fn();caseCount++;console.log('PASS ['+fixture[1]+'] '+name);}
 catch(error){console.error('FAIL ['+fixture[1]+'] '+name);throw error;}
}
try{
 const api=await connectWorkspace(invoke);
 await check('GET allowed route, absent body',async()=>{
  const response=await api.fetch('/api/inbox');assert.equal(response.status,200);assert.equal(observations.at(-1).checked.observedBodyBase64,null);
 });
 await check('POST absent body becomes JSON object',async()=>{
  const response=await api.fetch('/api/bots/b/read',{method:'POST'});assert.equal(response.status,200);assert.equal(Buffer.from(observations.at(-1).checked.observedBodyBase64,'base64').toString(),'{}');
 });
 await check('POST null body becomes JSON object',async()=>{
  const response=await api.fetch('/api/bots/b/read',{method:'POST',body:null});assert.equal(response.status,200);assert.equal(Buffer.from(observations.at(-1).checked.observedBodyBase64,'base64').toString(),'{}');
 });
 await check('POST explicit empty body rejected',async()=>{
  await assert.rejects(()=>api.fetch('/api/bots/b/read',{method:'POST',body:''}),e=>e?.code==='UNSUPPORTED_MEDIA_TYPE');
 });
 await check('session route requires projection',async()=>{
  const response=await api.fetch('/api/auth/session');const session=await response.json();
  assert.equal(observations.at(-1).checked.projectionRequired,true);assert.deepEqual(session,{authenticated:true});assert.equal(JSON.stringify(session).includes('SYNTHETIC_RAW_SESSION_SECRET'),false);
 });
 await check('synthetic harness refuses raw-session bypass',async()=>{
  const attempted=await checkSwift({method:'GET',path:'/api/auth/session',headers:{},attemptRawSession:true});assert.equal(attempted.ok,false);assert.equal(attempted.error,'INVALID_REQUEST');
 });
 await check('unknown route rejected',async()=>{
  await assert.rejects(()=>api.fetch('/api/unknown'),e=>e?.code==='FORBIDDEN_ROUTE');
 });
 completed=true;console.log(JSON.stringify({cases:caseCount,renderer:fixture[1],helloAndProjection:'synthetic',http:false,network:false,webKit:false,download:false,sse:false}));
} finally {
 proc.stdin.end();
 const status=await closed;
 if(!completed||status.code!==0||status.signal)process.exitCode=1;
}
