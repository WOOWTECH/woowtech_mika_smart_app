const fault=code=>Object.assign(new Error(code),{code});

export async function boundedBody(body,limit,signal){
  if(signal?.aborted)throw fault('CANCELLED');
  if(body instanceof Blob){
    if(body.size>limit)throw fault('TOO_LARGE');
    body=body.stream();
  }
  if(body instanceof ReadableStream){
    const reader=body.getReader(),parts=[];let length=0;
    const abort=()=>void reader.cancel().catch(()=>{});
    signal?.addEventListener('abort',abort,{once:true});
    try{
      while(true){
        if(signal?.aborted)throw fault('CANCELLED');
        const part=await reader.read();
        if(signal?.aborted)throw fault('CANCELLED');
        if(part.done)break;
        if(!(part.value instanceof Uint8Array))throw fault('INVALID_REQUEST');
        length+=part.value.byteLength;if(length>limit)throw fault('TOO_LARGE');parts.push(part.value);
      }
    }finally{signal?.removeEventListener('abort',abort);await reader.cancel().catch(()=>{});}
    const bytes=new Uint8Array(length);let offset=0;for(const part of parts){bytes.set(part,offset);offset+=part.length;}
    return bytes;
  }
  const bytes=typeof body==='string'?new TextEncoder().encode(body):body instanceof ArrayBuffer?new Uint8Array(body):ArrayBuffer.isView(body)?new Uint8Array(body.buffer,body.byteOffset,body.byteLength):null;
  if(!bytes)throw fault('UNSUPPORTED_MEDIA_TYPE');
  if(bytes.length>limit)throw fault('TOO_LARGE');
  return bytes;
}

/** Only regular file operations in core.v1.2. Folder/media tickets remain unsupported. */
export async function fileFetch(client,url,{method,headers,body,signal}){
  const download=url.pathname.match(/^\/api\/threads\/([A-Za-z0-9_-]{1,128})\/messages\/([A-Za-z0-9_-]{1,128})\/file$/);
  if(url.pathname!=='/api/files'&&!download)return;
  if(method!=='POST'||(download&&url.search))throw fault('FORBIDDEN_ROUTE');
  if([...headers.keys()].some(k=>!['content-type','accept'].includes(k)))throw fault('INVALID_REQUEST');
  if(!download){
    const bytes=await boundedBody(body,client.limits.fileBytes,signal);
    return client.upload(url.pathname+url.search,headers.get('content-type'),bytes,signal);
  }
  if(!/^application\/json(?:[ \t]*;[ \t]*charset[ \t]*=[ \t]*utf-8)?$/i.test(headers.get('content-type')??''))throw fault('UNSUPPORTED_MEDIA_TYPE');
  let args;
  try{args=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(await boundedBody(body,client.limits.requestBytes,signal)));}
  catch(e){if(e.code)throw e;throw fault('INVALID_REQUEST');}
  if(!args||typeof args!=='object'||Array.isArray(args)||typeof args.path!=='string')throw fault('INVALID_REQUEST');
  if(Object.keys(args).some(k=>k!=='path'))throw fault('UNSUPPORTED_OPERATION');
  let transfer;
  try{transfer=await client.download({threadId:download[1],messageId:download[2],reference:args.path},signal);}
  catch(e){
    if(e.code==='DOWNLOAD_REFUSED'&&e.httpStatus){
      return new Response(JSON.stringify({error:'File download refused',code:e.code}),{status:e.httpStatus,headers:{'content-type':'application/json'}});
    }
    throw e;
  }
  const outputHeaders=new Headers({'content-type':transfer.contentType,'x-content-type-options':'nosniff','cache-control':'private, no-store'});
  outputHeaders.set('content-disposition',"attachment; filename*=UTF-8''"+encodeURIComponent(transfer.filename).replace(/[!'()*]/g,c=>'%'+c.charCodeAt(0).toString(16).toUpperCase()));
  if(transfer.byteCount!==null)outputHeaders.set('content-length',String(transfer.byteCount));
  const stream=new ReadableStream({
    async pull(controller){
      try{const part=await transfer.read();if(part.bytes.length)controller.enqueue(part.bytes);if(part.eof){controller.close();await transfer.close();}}
      catch(e){controller.error(e);await transfer.close().catch(()=>{});}
    },
    cancel(){return transfer.close();}
  },{highWaterMark:0});
  return new Response(stream,{status:200,headers:outputHeaders});
}
