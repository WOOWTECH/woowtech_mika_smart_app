export const rendererCapability=Object.freeze({protocol:1,revision:'20261201-renderer-files-3',routePolicies:['woow.native-workspace.core.v1.2'],integration:'transport-fixture-only',fullWorkspace:false});
const encode = bytes => {let text='';for(let i=0;i<bytes.length;i+=8192)text+=String.fromCharCode(...bytes.subarray(i,i+8192));return btoa(text);};
const fault = code => Object.assign(new Error(code),{code});
const opaque=value=>typeof value==='string'&&/^[A-Za-z0-9_-]{1,128}$/.test(value);
const object=value=>value!==null&&typeof value==='object'&&!Array.isArray(value);
const cap=(value,max)=>Number.isSafeInteger(value)&&value>0&&value<=max;
const LIMIT_CAPS=Object.freeze({requestBytes:1048576,responseBytes:2097152,chunkBytes:65536,fileBytes:104857600,sseFrameBytes:1048576,requestTimeoutMs:30000});
function decode(value,max){
  if(typeof value!=='string')throw fault('INVALID_RESPONSE');
  if(value.length>4*Math.ceil(max/3))throw fault('TOO_LARGE');
  if(!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value))throw fault('INVALID_RESPONSE');
  const bytes=Uint8Array.from(atob(value),c=>c.charCodeAt(0));
  if(bytes.length>max)throw fault('TOO_LARGE');
  if(encode(bytes)!==value)throw fault('INVALID_RESPONSE');
  return bytes;
}
export class SseDecoder {
  #decoder=new TextDecoder('utf-8',{fatal:true});#text='';#data=[];#type='';#nextId;#frameBytes=0;
  cursor='';retry;
  constructor(limit=1048576,cursor=''){this.limit=limit;this.cursor=cursor;}
  push(bytes,eof=false){
    this.#text+=this.#decoder.decode(bytes,{stream:!eof});const events=[];
    while(true){
      const m=/[\r\n]/.exec(this.#text);if(!m)break;
      const index=m.index;if(this.#text[index]==='\r'&&index===this.#text.length-1&&!eof)break;
      const end=index+(this.#text[index]==='\r'&&this.#text[index+1]==='\n'?2:1),line=this.#text.slice(0,index);
      this.#text=this.#text.slice(end);this.#frameBytes+=new TextEncoder().encode(line).length+end-index;
      if(this.#frameBytes>this.limit)throw fault('TOO_LARGE');
      if(!line){
        if(this.#nextId!==undefined)this.cursor=this.#nextId;
        if(this.#data.length)events.push({type:this.#type||'message',data:this.#data.join('\n'),lastEventId:this.cursor});
        this.#data=[];this.#type='';this.#nextId=undefined;this.#frameBytes=0;continue;
      }
      if(line.startsWith(':'))continue;
      const colon=line.indexOf(':'),key=colon<0?line:line.slice(0,colon);let value=colon<0?'':line.slice(colon+1);if(value.startsWith(' '))value=value.slice(1);
      if(key==='data')this.#data.push(value);
      else if(key==='event')this.#type=value;
      else if(key==='id'&&!value.includes('\0'))this.#nextId=value;
      else if(key==='retry'&&/^\d+$/.test(value)&&Number.isSafeInteger(+value))this.retry=+value;
    }
    if(this.#frameBytes+new TextEncoder().encode(this.#text).length>this.limit)throw fault('TOO_LARGE');
    // An EOF without a blank line never commits an unfinished event or cursor.
    if(eof){this.#text='';this.#data=[];this.#nextId=undefined;this.#frameBytes=0;}
    return events;
  }
}
export async function connectWorkspace(invoke,routePolicy=rendererCapability.routePolicies[0]){
  if(typeof invoke!=='function')throw fault('UPGRADE_REQUIRED');
  let sequence=0,active=true,context;const pending=new Map();
  const hello=await invoke({v:1,id:'hello',op:'hello',args:{rendererProtocol:1,routePolicy}});
  if(hello?.v!==1||hello.id!=='hello'||hello.ok!==true||hello.result?.protocol!==1||hello.result.routePolicy!==routePolicy||!opaque(hello.context)||hello.result.session?.kind!=='session'||hello.result.session.id!==hello.context||!Array.isArray(hello.result.operations))throw fault('UPGRADE_REQUIRED');
  const listed=hello.result.operations;
  if(listed.length>64||listed.some(op=>typeof op!=='string'||!/^[a-z.]{1,32}$/.test(op))||new Set(listed).size!==listed.length||!listed.includes('request')||!listed.includes('cancel'))throw fault('UPGRADE_REQUIRED');
  if(!object(hello.result.limits)||Object.entries(LIMIT_CAPS).some(([key,max])=>!cap(hello.result.limits[key],max)))throw fault('UPGRADE_REQUIRED');
  context=hello.context;const operations=new Set(listed),limits=Object.freeze({...hello.result.limits});
  function sendCancel(requestId){
    try{Promise.resolve(invoke({v:1,id:'cancel'+(++sequence),context,op:'cancel',args:{requestId}})).catch(()=>{});}catch{}
  }
  function freeze(){active=false;for(const interrupt of pending.values())interrupt('SESSION_ENDED');}
  async function call(op,args={},signal){
    if(!active)throw fault('SESSION_ENDED');if(!operations.has(op))throw fault('UNSUPPORTED_OPERATION');if(signal?.aborted)throw fault('CANCELLED');
    const id='r'+(++sequence);let rejectLocal,cancelSent=false;
    const interrupted=new Promise((_,reject)=>{rejectLocal=reject;});
    const interrupt=code=>{if(!cancelSent){cancelSent=true;rejectLocal(fault(code));sendCancel(id);}};
    pending.set(id,interrupt);
    const abort=()=>interrupt('CANCELLED');
    signal?.addEventListener('abort',abort,{once:true});
    const timeout=setTimeout(()=>interrupt('NETWORK_FAILURE'),limits.requestTimeoutMs);
    try{
      const original=Promise.resolve().then(()=>{if(!active)throw fault('SESSION_ENDED');if(signal?.aborted)throw fault('CANCELLED');return invoke({v:1,id,context,op,args});});
      const r=await Promise.race([original,interrupted]);
      if(!active)throw fault('SESSION_ENDED');if(signal?.aborted)throw fault('CANCELLED');
      if(!r||r.id!==id||r.v!==1)throw fault('INVALID_RESPONSE');
      if(!r.ok){
        if(r.error?.code==='SESSION_ENDED'||r.error?.code==='STALE_CONTEXT')freeze();
        const error=fault(typeof r.error?.code==='string'&&/^[A-Z_]{1,64}$/.test(r.error.code)?r.error.code:'INVALID_RESPONSE');
        if(Number.isInteger(r.error?.httpStatus)&&r.error.httpStatus>=400&&r.error.httpStatus<=599)error.httpStatus=r.error.httpStatus;
        throw error;
      }
      if(r.ok!==true)throw fault('INVALID_RESPONSE');
      if(r.context!==context){freeze();throw fault('STALE_CONTEXT');}
      if(!object(r.result))throw fault('INVALID_RESPONSE');return r.result;
    }finally{clearTimeout(timeout);pending.delete(id);signal?.removeEventListener('abort',abort);}
  }
  function response(r){
    if(!Number.isInteger(r.status)||r.status<200||r.status>599)throw fault('INVALID_RESPONSE');
    const bytes=decode(r.bodyBase64,limits.responseBytes);
    const noBody=[204,205,304].includes(r.status);
    if(noBody&&bytes.length)throw fault('INVALID_RESPONSE');
    return new Response(noBody?null:bytes,{status:r.status,headers:r.headers});
  }
  function suppress(op,args){void call(op,args).catch(()=>{});}
  function cursorValue(value){if(typeof value!=='string'||(value!==''&&!/^[A-Za-z0-9:_-]{1,128}$/.test(value)))throw fault('INVALID_REQUEST');return value;}
  function validRead(p,expected){
    if(!Number.isSafeInteger(p.sequence)||p.sequence!==expected||typeof p.eof!=='boolean')throw fault('INVALID_RESPONSE');
    return decode(p.bytesBase64,limits.chunkBytes);
  }
  return {
    capability:{...rendererCapability,routePolicy,operations:[...operations]},session:hello.result.session,limits,
    async fetch(target,init={}){
      if(typeof target!=='string'||!target.startsWith('/api/'))throw fault('FORBIDDEN_ROUTE');
      const method=(init.method||'GET').toUpperCase(),headers=Object.fromEntries(new Headers(init.headers));
      let body;
      if(init.body!==undefined&&init.body!==null){if(typeof init.body!=='string')throw fault('UNSUPPORTED_MEDIA_TYPE');body=new TextEncoder().encode(init.body);}
      if(method==='POST'){
        headers['content-type']||='application/json';
        body??=new TextEncoder().encode('{}');
      }
      if(body&&body.length>limits.requestBytes)throw fault('TOO_LARGE');
      const r=await call('request',{method,path:target,headers,...(body?{bodyBase64:encode(body)}:{})},init.signal);
      return response(r);
    },
    async events(lastEventId=''){
      cursorValue(lastEventId);
      const r=await call('events.open',{path:'/api/events?screens=off&frames=thread&window=1',...(lastEventId?{lastEventId}:{})});
      if(!opaque(r.stream)||r.contentType!=='text/event-stream')throw fault('INVALID_RESPONSE');
      const decoder=new SseDecoder(limits.sseFrameBytes,lastEventId);let closed=false,reading=false,nextSequence=0;
      return{
        get cursor(){return decoder.cursor;},
        async read(waitMs=1000){
          if(closed)throw fault('CANCELLED');if(reading)throw fault('BUSY');if(!Number.isInteger(waitMs)||waitMs<0||waitMs>15000)throw fault('INVALID_REQUEST');
          reading=true;
          try{
            const p=await call('events.read',{stream:r.stream,maxBytes:limits.chunkBytes,waitMs});
            if(closed)throw fault('CANCELLED');
            if(p.stream!==r.stream||typeof p.timedOut!=='boolean')throw fault('INVALID_RESPONSE');
            const bytes=validRead(p,nextSequence);
            if(p.timedOut&&(bytes.length>0||p.eof))throw fault('INVALID_RESPONSE');
            const events=decoder.push(bytes,p.eof);nextSequence++;
            return{events,eof:p.eof,timedOut:p.timedOut};
          }catch(e){closed=true;suppress('events.close',{stream:r.stream});throw e;}finally{reading=false;}
        },
        async close(){if(!closed){closed=true;await call('events.close',{stream:r.stream});}}
      };
    },
    async upload(path,contentType,bytes,signal){
      if(!(bytes instanceof Uint8Array)||bytes.length>limits.fileBytes)throw fault('TOO_LARGE');
      const r=await call('upload.open',{path,contentType,byteCount:bytes.length},signal);let finished=false;
      if(!opaque(r.transfer))throw fault('INVALID_RESPONSE');
      try{
        let seq=0;
        for(let pos=0;pos<bytes.length;pos+=limits.chunkBytes){
          const end=Math.min(pos+limits.chunkBytes,bytes.length);
          const ack=await call('upload.write',{transfer:r.transfer,sequence:seq,bytesBase64:encode(bytes.subarray(pos,end))},signal);
          if(ack.nextSequence!==seq+1||ack.acceptedBytes!==end)throw fault('INVALID_RESPONSE');seq++;
        }
        const out=await call('upload.finish',{transfer:r.transfer},signal);
        const res=response({...out,headers:{'content-type':'application/json'}});finished=true;return res;
      }
      finally{if(!finished)await call('transfer.cancel',{transfer:r.transfer}).catch(()=>{});}
    },
    async download(args,signal){
      const r=await call('download.open',args,signal);if(!opaque(r.transfer))throw fault('INVALID_RESPONSE');
      if(typeof r.filename!=='string'||!r.filename||new TextEncoder().encode(r.filename).length>255||/[\\/\x00-\x1f\x7f-\x9f]/.test(r.filename)||['.','..'].includes(r.filename)||typeof r.contentType!=='string'||!r.contentType||r.contentType.length>128||/[\x00-\x1f\x7f]/.test(r.contentType)){
        suppress('transfer.cancel',{transfer:r.transfer});throw fault('INVALID_RESPONSE');
      }
      if(r.byteCount!==null&&(!Number.isSafeInteger(r.byteCount)||r.byteCount<0||r.byteCount>limits.fileBytes)){suppress('transfer.cancel',{transfer:r.transfer});throw fault('INVALID_RESPONSE');}
      let closed=false,reading=false,nextSequence=0,receivedBytes=0;
      const abort=()=>{closed=true;suppress('transfer.cancel',{transfer:r.transfer});};
      signal?.addEventListener('abort',abort,{once:true});
      if(signal?.aborted){abort();throw fault('CANCELLED');}
      return{...r,
        async read(){
          if(closed)throw fault('CANCELLED');if(reading)throw fault('BUSY');reading=true;
          try{
            const p=await call('download.read',{transfer:r.transfer,maxBytes:limits.chunkBytes},signal);if(closed)throw fault('CANCELLED');
            const bytes=validRead(p,nextSequence),total=receivedBytes+bytes.length;
            if(total>limits.fileBytes)throw fault('TOO_LARGE');
            if(r.byteCount!==null&&(total>r.byteCount||(p.eof&&total!==r.byteCount)))throw fault('INVALID_RESPONSE');
            receivedBytes=total;nextSequence++;return{...p,bytes};
          }catch(e){closed=true;signal?.removeEventListener('abort',abort);suppress('transfer.cancel',{transfer:r.transfer});throw e;}finally{reading=false;}
        },
        async close(){signal?.removeEventListener('abort',abort);if(!closed){closed=true;await call('transfer.cancel',{transfer:r.transfer});}}
      };
    },
    async logout(){try{return await call('logout');}finally{freeze();}},
    freeze
  };
}
