/* Runs the actual injected script with a transport double; not a WebView/gesture/OS test. */
const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const {File} = require('node:buffer');
const script = fs.readFileSync(require('node:path').join(__dirname,'../../app/src/main/assets/woowtechbot/web-share.js'),'utf8');
const flush = () => new Promise(r => setImmediate(r));
function fixture({frame=false, existing=false, auto=true} = {}) {
  const sent = [], events = {}, timers = new Map(); let tid = 0;
  const ctx = {navigator:{userActivation:{isActive:true}}, document:{baseURI:'https://share.invalid/base/',visibilityState:'visible',addEventListener:(k,f) => { events[k]=f; }},
    TextEncoder, URL, File, Uint8Array, DOMException, btoa, isSecureContext:true,
    addEventListener:(k,f)=>{events[k]=f;}, setTimeout:f=>{timers.set(++tid,f);return tid;}, clearTimeout:id=>timers.delete(id)};
  if (existing) { ctx.navigator.share=()=> 'original'; ctx.navigator.canShare=()=>true; }
  ctx.window=ctx; ctx.top=frame ? {} : ctx;
  const send = msg => ctx.__pocoWebShareNative.onmessage({data:JSON.stringify(msg)});
  ctx.__pocoWebShareNative = {postMessage(raw) {
    const m = JSON.parse(raw); sent.push(m);
    if (!auto) return;
    if (m.op==='bind') queueMicrotask(()=>send({op:'bound',epoch:m.epoch}));
    if (m.op==='begin' || m.op==='chunk') queueMicrotask(()=>send({op:'ack',epoch:m.epoch,id:m.id,seq:m.seq||0}));
  }};
  vm.createContext(ctx); vm.runInContext(script,ctx);
  return {ctx,sent,events,timers,send, async bind(epoch='epoch1') {ctx.__pocoWebShareBind(epoch);await flush();},
    run(code) {return vm.runInContext(code,ctx);}, async settle(error) {
      const m=sent.findLast(x=>x.op==='begin'); send({op:'result',epoch:m.epoch,id:m.id,...(error?{error}:{})}); await flush();
    }};
}
test('does not inject into iframe or overwrite existing navigator methods',()=>{
  assert.equal(fixture({frame:true}).ctx.navigator.share,undefined);
  assert.equal(fixture({existing:true}).ctx.navigator.share(),'original');
});
test('canShare waits for binding and validates conservative CSV/PNG metadata and sizes',async()=>{
  const f=fixture(); assert.equal(f.ctx.navigator.canShare({text:'ok'}),false); await f.bind();
  assert.equal(f.run(`navigator.canShare({files:[new File(['x'],'資料.csv',{type:'text/csv'})]})`),true);
  for (const expr of [`{files:[new File(['x'],'../a.csv',{type:'text/csv'})]}`,`{files:[new File(['x'],'csv',{type:'text/csv'})]}`,
    `{files:[new File(['x'],'a.zip',{type:'application/zip'})]}`,`{files:[new File([new Uint8Array(2097153)],'a.csv',{type:'text/csv'})]}`,
    `{files:Array.from({length:5},()=>new File(['x'],'a.csv',{type:'text/csv'}))}`,`{text:'\u202e bad'}`,`{url:'http://share.invalid'}`,`{}`]) {
    assert.equal(f.run(`navigator.canShare(${expr})`),false,expr);
  }
});
test('gesture is an additional JS check, no transport before activation',async()=>{
  const f=fixture(); await f.bind(); f.ctx.navigator.userActivation.isActive=false;
  await assert.rejects(f.ctx.navigator.share({text:'x'}),{name:'NotAllowedError'});
  assert.equal(f.sent.filter(x=>x.op==='begin').length,0);
});
test('actual script sends exact three bounded chunks, finish waits for native selection',async()=>{
  const f=fixture(); await f.bind();
  let done=false;
  const promise=f.run(`navigator.share({files:[new File(['abc,42\\n'.repeat(10000)],'rows.csv',{type:'text/csv'})]})`).then(()=>{done=true;});
  for(let i=0;i<30 && !f.sent.some(x=>x.op==='finish');i++) await flush();
  assert.equal(f.sent.at(-1).op,'finish');
  const chunks=f.sent.filter(x=>x.op==='chunk'); assert.equal(chunks.length,3);
  assert.deepEqual(chunks.map(x=>x.offset),[0,32768,65536]);
  assert.deepEqual(chunks.map(x=>x.seq),[1,2,3]);
  assert.equal(Buffer.concat(chunks.map(x=>Buffer.from(x.data,'base64'))).toString(),'abc,42\n'.repeat(10000));
  const start=f.sent.find(x=>x.op==='begin');
  f.send({op:'choosing',epoch:start.epoch,id:start.id}); await flush(); assert.equal(done,false);
  f.ctx.document.visibilityState='hidden'; f.send({op:'suspend',epoch:start.epoch});
  await flush(); assert.equal(done,false);
  await f.settle(); await promise; assert.equal(done,true);
});
test('native and chooser cancellation reject AbortError; later share can proceed',async()=>{
  const f=fixture(); await f.bind();
  for(let i=0;i<2;i++) {
    const p=f.ctx.navigator.share({text:'x'}); const rejected=assert.rejects(p,{name:'AbortError'});
    await flush(); const start=f.sent.filter(x=>x.op==='begin').at(-1);
    if(i) f.send({op:'choosing',epoch:start.epoch,id:start.id});
    f.send({op:'result',epoch:start.epoch,id:start.id,error:'AbortError'}); await rejected;
  }
});
test('retirement rejects old pending and old epoch ACK cannot bind new document',async()=>{
  const f=fixture({auto:false}); f.ctx.__pocoWebShareBind('old'); f.send({op:'bound',epoch:'old'});
  const p=f.ctx.navigator.share({text:'x'}); const rejected=assert.rejects(p,{name:'AbortError'});
  f.ctx.__pocoWebShareBind('new'); await rejected;
  f.send({op:'bound',epoch:'old'}); assert.equal(f.ctx.navigator.canShare({text:'x'}),false);
  f.send({op:'bound',epoch:'new'}); assert.equal(f.ctx.navigator.canShare({text:'x'}),true);
});
test('one request and one chunk await ACK; duplicate request rejected',async()=>{
  const f=fixture({auto:false}); f.ctx.__pocoWebShareBind('e'); f.send({op:'bound',epoch:'e'});
  const p=f.run(`navigator.share({files:[new File(['x'.repeat(70000)],'a.csv',{type:'text/csv'})]})`);
  const cancelled=assert.rejects(p,{name:'AbortError'});
  await assert.rejects(f.ctx.navigator.share({text:'other'}),{name:'InvalidStateError'});
  assert.equal(f.sent.filter(x=>x.op==='chunk').length,0);
  const begin=f.sent.find(x=>x.op==='begin'); f.send({op:'ack',epoch:'e',id:begin.id,seq:0});
  for(let i=0;i<10&&!f.sent.some(x=>x.op==='chunk');i++) await flush();
  assert.equal(f.sent.filter(x=>x.op==='chunk').length,1); await flush();
  assert.equal(f.sent.filter(x=>x.op==='chunk').length,1);
  f.events.pagehide(); await cancelled;
});
test('timeout and native error settle once and do not retry',async()=>{
  const f=fixture();await f.bind(); const p=f.ctx.navigator.share({text:'x'});
  const rejected=assert.rejects(p,{name:'AbortError'}); [...f.timers.values()][0](); await rejected;
  const second=f.ctx.navigator.share({text:'x'}); const failed=assert.rejects(second,{name:'DataError'});
  await flush();const start=f.sent.filter(x=>x.op==='begin').at(-1);
  f.send({op:'result',epoch:start.epoch,id:start.id,error:'DataError'});await failed;
});
test('chooser result survives resume rebind delivered ahead of its old-proxy reply',async()=>{
  const f=fixture(); await f.bind('before');
  let settled=false; const p=f.ctx.navigator.share({text:'x'}).then(()=>{settled=true;});
  await flush();const start=f.sent.find(x=>x.op==='begin');
  f.send({op:'choosing',epoch:'before',id:start.id});
  f.send({op:'suspend',epoch:'before'}); f.send({op:'retire',epoch:'before'});
  await f.bind('after'); assert.equal(settled,false);
  f.send({op:'result',epoch:'before',id:start.id}); await p; assert.equal(settled,true);
});
test('host chooser guard NotAllowedError is preserved before begin ACK and after finish',async()=>{
  for (const beforeAck of [true,false]) {
    const f=fixture({auto:!beforeAck});
    if(beforeAck) { f.ctx.__pocoWebShareBind('guard'); f.send({op:'bound',epoch:'guard'}); }
    else await f.bind('guard');
    const p=f.run(`navigator.share({files:[new File(['name,value\\nrow,42\\n'],'rows.csv',{type:'text/csv'})]})`);
    const denied=assert.rejects(p,{name:'NotAllowedError'});
    if(!beforeAck) {
      for(let i=0;i<30&&!f.sent.some(x=>x.op==='finish');i++) await flush();
      assert.equal(f.sent.at(-1).op,'finish');
    }
    const start=f.sent.find(x=>x.op==='begin');
    f.send({op:'result',epoch:start.epoch,id:start.id,error:'NotAllowedError'});
    await denied; await flush();
    assert.equal(f.timers.size,0);
    if(beforeAck) assert.equal(f.sent.some(x=>x.op==='chunk'||x.op==='finish'),false);
    // A late successful result cannot resurrect a denied request or block a later request.
    f.send({op:'result',epoch:start.epoch,id:start.id});
    const retry=f.ctx.navigator.share({text:'retry'}); const cancelled=assert.rejects(retry,{name:'AbortError'});
    assert.equal(f.sent.filter(x=>x.op==='begin').length,2);
    f.events.pagehide(); await cancelled;
  }
});
