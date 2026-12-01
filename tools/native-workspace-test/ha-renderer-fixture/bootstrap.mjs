import {connectWorkspace} from './renderer-client.mjs';
import {boundedBody,fileFetch} from './file-fetch.mjs';

const fault=code=>Object.assign(new Error(code),{code});
const json=value=>new Response(JSON.stringify(value),{status:200,headers:{'content-type':'application/json'}});
const controls=/[\x00-\x1f\x7f]/;
const ended=error=>['SESSION_ENDED','STALE_CONTEXT','ENVIRONMENT_CHANGED'].includes(error?.code);

/** Called before importing app modules. Native hosts still authenticate every callback independently. */
export async function bootstrapNativeWorkspace({invoke,loadApp,realm=globalThis}){
  if(typeof loadApp!=='function'||realm.location.protocol!=='https:')throw fault('UPGRADE_REQUIRED');
  const origin=realm.location.origin;
  let active=true,client;
  const streams=new Set();
  let streamBarrier=Promise.resolve();
  const denied=()=>{throw fault(active?'UNSUPPORTED_OPERATION':'SESSION_ENDED');};
  const ready=connectWorkspace(invoke);
  // Never restore a cookie transport after failure, logout, or document retirement.
  realm.fetch=async(input,init={})=>{
    if(!active)throw fault('SESSION_ENDED');
    await ready;
    if(!active)throw fault('SESSION_ENDED');
    const request=input instanceof realm.Request?input:null;
    const raw=request?request.url:String(input);
    if(controls.test(raw)||raw.includes('\\'))throw fault('FORBIDDEN_ROUTE');
    const rawPath=raw.replace(/^[a-z][a-z0-9+.-]*:\/\/[^/]*/i,'').split(/[?#]/,1)[0];
    if(rawPath.split('/').some(segment=>/^(?:\.|%2e){1,2}$/i.test(segment)))throw fault('FORBIDDEN_ROUTE');
    const url=new URL(raw,origin);
    if(url.origin!==origin||url.username||url.password||url.hash||!url.pathname.startsWith('/api/'))throw fault('FORBIDDEN_ROUTE');
    const method=(init.method??request?.method??'GET').toUpperCase();
    const headers=new Headers(init.headers??request?.headers);
    if(headers.has('authorization')||headers.has('cookie'))throw fault('INVALID_REQUEST');
    const background=headers.get('x-omb-background');
    if(background!==null&&background!=='1')throw fault('INVALID_REQUEST');
    headers.delete('x-omb-background');
    let headerBytes=0;
    for(const [name,value]of headers){
      if(!['accept','content-type','if-match','if-none-match'].includes(name)||/[\x00-\x08\x0a-\x1f\x7f]/.test(value))throw fault('INVALID_REQUEST');
      const bytes=new TextEncoder().encode(value).length;
      headerBytes+=name.length+bytes;if(bytes>2048||headerBytes>4096)throw fault('TOO_LARGE');
    }
    if(method==='GET'&&headers.get('content-type')?.toLowerCase()==='application/json')headers.delete('content-type');
    let body=init.body;
    const signal=init.signal??request?.signal;
    if(signal?.aborted)throw fault('CANCELLED');
    try{
      const file=await fileFetch(client,url,{method,headers,body:body??request?.clone().body,signal});
      if(file)return file;
    }catch(error){if(ended(error))retire();throw error;}
    if(body===undefined&&request?.body){
      body=new TextDecoder('utf-8',{fatal:true}).decode(await boundedBody(request.clone().body,client.limits.requestBytes,signal));
    }
    if(signal?.aborted)throw fault('CANCELLED');
    if(method==='GET'&&url.pathname==='/api/auth/session'&&!url.search){
      if(body!==undefined&&body!==null)throw fault('INVALID_REQUEST');
      return json(client.session);
    }
    if(method==='POST'&&url.pathname==='/api/auth/logout'&&!url.search){
      if(body!==undefined&&body!==null&&body!=='{}')throw fault('INVALID_REQUEST');
      try{return json(await client.logout());}finally{retire();}
    }
    try{return await client.fetch(url.pathname+url.search,{method,headers,body,signal});}
    catch(error){if(ended(error))retire();throw error;}
  };
  realm.XMLHttpRequest=class {constructor(){denied();}};
  realm.WebSocket=class {constructor(){denied();}};
  if(realm.navigator)Object.defineProperty(realm.navigator,'sendBeacon',{configurable:true,value:denied});
  class NativeEvents extends realm.EventTarget{
    static CONNECTING=0;static OPEN=1;static CLOSED=2;
    CONNECTING=0;OPEN=1;CLOSED=2;readyState=0;withCredentials=false;
    onopen=null;onmessage=null;onerror=null;
    #closed=false;#stream;#completion;
    constructor(input,options={}){
      super();
      if(!active)throw fault('SESSION_ENDED');
      const raw=String(input);
      if(controls.test(raw)||raw.includes('\\'))throw fault('FORBIDDEN_ROUTE');
      const url=new URL(raw,origin);
      if(url.origin!==origin||url.username||url.password||url.hash||url.pathname!=='/api/events'||options.withCredentials)throw fault('FORBIDDEN_ROUTE');
      const params=url.searchParams,keys=new Set();
      for(const [key]of params){if(keys.has(key)||!['screens','window','frames','since'].includes(key))throw fault('FORBIDDEN_ROUTE');keys.add(key);}
      if(params.get('screens')!=='off'||params.get('frames')!=='thread'||params.get('window')!=='1')throw fault('UNSUPPORTED_OPERATION');
      const cursor=params.get('since')??'';
      if(cursor&&!/^[A-Za-z0-9:_-]{1,128}$/.test(cursor))throw fault('INVALID_REQUEST');
      this.url=url.href;streams.add(this);
      const previous=streamBarrier;
      this.#completion=this.#run(previous,cursor);
      streamBarrier=this.#completion.catch(()=>{});
    }
    #emit(type,event=new Event(type)){
      this.dispatchEvent(event);
      const handler=this['on'+type];if(typeof handler==='function')handler.call(this,event);
    }
    async #run(previous,cursor){
      try{
        await previous;await ready;
        if(this.#closed||!active)return;
        this.#stream=await client.events(cursor);
        if(this.#closed||!active)return;
        this.readyState=1;this.#emit('open');
        while(!this.#closed&&active){
          const part=await this.#stream.read(1000);
          if(this.#closed||!active)break;
          for(const event of part.events){
            if(this.#closed||!active)break;
            this.#emit(event.type,new realm.MessageEvent(event.type,{data:event.data,lastEventId:event.lastEventId,origin}));
          }
          if(part.eof)throw fault('NETWORK_FAILURE');
        }
      }catch(error){
        if(ended(error))retire();
        if(!this.#closed&&active){this.readyState=2;this.#emit('error');}
      }finally{
        this.#closed=true;this.readyState=2;streams.delete(this);
        await this.#stream?.close().catch(()=>{});
      }
    }
    close(){this.#closed=true;this.readyState=2;void this.#stream?.close().catch(()=>{});}
  }
  realm.EventSource=NativeEvents;
  function retire(){
    if(!active)return;active=false;
    for(const stream of streams)stream.close();
    client?.freeze();
  }
  realm.addEventListener('pagehide',retire,{once:true});
  try{
    client=await ready;
    if(!active){client.freeze();throw fault('SESSION_ENDED');}
    const result=await loadApp();
    return{client,result,retire,capability:{fullWorkspace:false,revision:'20261201-bootstrap-1'}};
  }catch(error){retire();throw error;}
}
