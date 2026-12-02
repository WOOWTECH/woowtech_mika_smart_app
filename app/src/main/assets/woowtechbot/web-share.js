/* Conservative Web Share adapter. Native confirmation is authorization; JS activation/epoch are not. */
(() => {
  'use strict';
  if (window.top !== window || !window.isSecureContext ||
      typeof navigator.share === 'function' || typeof navigator.canShare === 'function') return;
  const bridge = window.__pocoWebShareNative;
  if (!bridge || typeof bridge.postMessage !== 'function') return;
  const MAX_FILE = 2 * 1024 * 1024, MAX_TOTAL = 4 * 1024 * 1024, CHUNK = 32768;
  const types = {'image/png':['png'], 'image/jpeg':['jpg','jpeg'], 'application/pdf':['pdf'],
                 'text/plain':['txt'], 'text/csv':['csv']};
  const encoder = new TextEncoder();
  let epoch = null, ready = false, pending = null, counter = 0;
  const error = name => name === 'TypeError' ? new TypeError('Unsupported share data') : new DOMException('Share ' + name, name);
  const safe = (s, max) => {
    if (typeof s !== 'string' || s.length > max || encoder.encode(s).length > max ||
        /[\x00-\x08\x0b-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/u.test(s)) return false;
    // Do not let UTF-8 replacement silently change filenames/previews.
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if (c >= 0xd800 && c <= 0xdbff) {
        const next = s.charCodeAt(++i);
        if (!(next >= 0xdc00 && next <= 0xdfff)) return false;
      } else if (c >= 0xdc00 && c <= 0xdfff) return false;
    }
    return true;
  };
  function snapshot(data) {
    if (!data || typeof data !== 'object') throw error('TypeError');
    const payload = {}, files = [];
    for (const [key, limit] of [['title',1024], ['text',8192]]) {
      if (key in data) {
        const value = data[key];
        if (!safe(value, limit)) throw error('TypeError');
        payload[key] = value;
      }
    }
    if ('url' in data) {
      const raw = data.url;
      if (!safe(raw, 2048) || !raw || /[\s\\]/u.test(raw)) throw error('TypeError');
      const url = new URL(raw, document.baseURI);
      if (url.protocol !== 'https:' || !url.hostname || url.username || url.password || !safe(url.href,2048)) throw error('TypeError');
      payload.url = url.href;
    }
    if ('files' in data) {
      const input = data.files;
      if (!Array.isArray(input) || input.length > 4) throw error('TypeError');
      for (const f of input) {
        if (!(f instanceof File) || !types[f.type] || f.size < 1 || f.size > MAX_FILE ||
            !safe(f.name,128) || !f.name.trim() || f.name !== f.name.trim() || f.name.startsWith('.') ||
            /[/\\:\x00-\x1f\x7f-\x9f]/u.test(f.name) || f.name.lastIndexOf('.') < 1 ||
            !types[f.type].includes(f.name.split('.').pop().toLowerCase())) throw error('TypeError');
        files.push(f);
      }
    }
    if (files.reduce((n,f) => n + f.size,0) > MAX_TOTAL ||
        (!payload.title && !payload.text && !payload.url && !files.length)) throw error('TypeError');
    payload.files = files.map(f => ({name:f.name, type:f.type, size:f.size}));
    return {payload, files};
  }
  function send(p, op, extra = {}) {
    bridge.postMessage(JSON.stringify(Object.assign({v:1, op, epoch:p.epoch, id:p.id}, extra)));
  }
  function settle(p, name) {
    if (pending !== p) return;
    pending = null; clearTimeout(p.timer);
    if (p.ack) { p.ack.reject(error(name || 'AbortError')); p.ack = null; }
    if (name) p.reject(error(name)); else p.resolve();
  }
  function cancel(name = 'AbortError') {
    const p = pending;
    if (p) { try { send(p, 'cancel'); } catch (_) {} settle(p, name); }
  }
  function ack(p, seq, op, extra) {
    return new Promise((resolve, reject) => {
      if (pending !== p) { reject(error('AbortError')); return; }
      p.ack = {seq, resolve, reject};
      try { send(p, op, extra); } catch (_) { p.ack = null; reject(error('NotAllowedError')); }
    });
  }
  bridge.onmessage = event => {
    let message;
    try { message = JSON.parse(event.data); } catch (_) { return; }
    // Host resume may rebind before the chooser result's WebView IPC is delivered. The result still
    // belongs to this closure's outstanding chooser request, not the newly bound request epoch.
    if (message.op === 'result' && pending && pending.choosing &&
        message.epoch === pending.epoch && message.id === pending.id) { settle(pending,message.error); return; }
    if (message.epoch !== epoch) return;
    if (message.op === 'bound') { ready = true; return; }
    if (message.op === 'suspend') { ready = false; return; }
    if (message.op === 'retire') {
      ready = false; if (!pending || !pending.choosing) cancel(); epoch = null; return;
    }
    const p = pending;
    if (!p || message.id !== p.id) return;
    if (message.op === 'choosing') {
      p.choosing = true; clearTimeout(p.timer);
      p.timer = setTimeout(() => { if (pending === p) cancel(); }, 125000);
    } else if (message.op === 'ack' && p.ack && message.seq === p.ack.seq) {
      const wait = p.ack; p.ack = null; wait.resolve();
    } else if (message.op === 'result') settle(p, message.error);
  };
  Object.defineProperty(window, '__pocoWebShareBind', {value: value => {
    if (typeof value !== 'string' || value.length > 64) return;
    if (!pending || !pending.choosing) cancel();
    ready = false; epoch = value;
    bridge.postMessage(JSON.stringify({v:1, op:'bind', epoch}));
  }});
  Object.defineProperties(navigator, {
    canShare: {configurable:true, value(data) {
      if (!ready || document.visibilityState !== 'visible') return false;
      try { snapshot(data); return true; } catch (_) { return false; }
    }},
    share: {configurable:true, value(data) {
      if (!ready || document.visibilityState !== 'visible') return Promise.reject(error('InvalidStateError'));
      if (pending) return Promise.reject(error('InvalidStateError'));
      // Extra check only. Renderer assertions are never native authorization.
      if (!navigator.userActivation || !navigator.userActivation.isActive) return Promise.reject(error('NotAllowedError'));
      let input;
      try { input = snapshot(data); } catch (_) { return Promise.reject(error('TypeError')); }
      return new Promise((resolve,reject) => {
        const p = {id:String(++counter), epoch, resolve,reject,ack:null,timer:null};
        pending = p;
        p.timer = setTimeout(() => { if (pending === p) cancel(); }, 60000);
        (async () => {
          await ack(p, 0, 'begin', {payload:input.payload, active:true});
          let seq = 0;
          for (let index = 0; index < input.files.length; index++) {
            const file = input.files[index];
            for (let offset = 0; offset < file.size; offset += CHUNK) {
              if (pending !== p) throw error('AbortError');
              const bytes = new Uint8Array(await file.slice(offset, offset + CHUNK).arrayBuffer());
              if (pending !== p) throw error('AbortError');
              let binary = '';
              for (const b of bytes) binary += String.fromCharCode(b);
              await ack(p, ++seq, 'chunk', {seq, index, offset, data:btoa(binary)});
            }
          }
          if (pending === p) send(p,'finish');
        })().catch(e => { if (pending === p) cancel(e.name === 'TypeError' ? 'TypeError' : 'AbortError'); });
      });
    }}
  });
  addEventListener('pagehide', () => { ready = false; cancel(); });
  // Native pause owns cancellation. Do not race the chooser's "choosing" reply against a WebView
  // visibilitychange event carried over a different IPC channel.
})();
