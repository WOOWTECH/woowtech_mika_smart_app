var WorkspaceBootstrapCandidate = (() => {
  var __defProp = Object.defineProperty;
  var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
  var __getOwnPropNames = Object.getOwnPropertyNames;
  var __hasOwnProp = Object.prototype.hasOwnProperty;
  var __export = (target, all) => {
    for (var name in all)
      __defProp(target, name, { get: all[name], enumerable: true });
  };
  var __copyProps = (to, from, except, desc) => {
    if (from && typeof from === "object" || typeof from === "function") {
      for (let key of __getOwnPropNames(from))
        if (!__hasOwnProp.call(to, key) && key !== except)
          __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
    }
    return to;
  };
  var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);

  // bootstrap.mjs
  var bootstrap_exports = {};
  __export(bootstrap_exports, {
    bootstrapNativeWorkspace: () => bootstrapNativeWorkspace
  });

  // renderer-client.mjs
  var rendererCapability = Object.freeze({ protocol: 1, revision: "20261201-renderer-files-3", routePolicies: ["woow.native-workspace.core.v1.2"], integration: "transport-fixture-only", fullWorkspace: false });
  var encode = (bytes) => {
    let text = "";
    for (let i = 0; i < bytes.length; i += 8192) text += String.fromCharCode(...bytes.subarray(i, i + 8192));
    return btoa(text);
  };
  var fault = (code) => Object.assign(new Error(code), { code });
  var opaque = (value) => typeof value === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(value);
  var object = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
  var cap = (value, max) => Number.isSafeInteger(value) && value > 0 && value <= max;
  var LIMIT_CAPS = Object.freeze({ requestBytes: 1048576, responseBytes: 2097152, chunkBytes: 65536, fileBytes: 104857600, sseFrameBytes: 1048576, requestTimeoutMs: 3e4 });
  function decode(value, max) {
    if (typeof value !== "string") throw fault("INVALID_RESPONSE");
    if (value.length > 4 * Math.ceil(max / 3)) throw fault("TOO_LARGE");
    if (!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value)) throw fault("INVALID_RESPONSE");
    const bytes = Uint8Array.from(atob(value), (c) => c.charCodeAt(0));
    if (bytes.length > max) throw fault("TOO_LARGE");
    if (encode(bytes) !== value) throw fault("INVALID_RESPONSE");
    return bytes;
  }
  var SseDecoder = class {
    #decoder = new TextDecoder("utf-8", { fatal: true });
    #text = "";
    #data = [];
    #type = "";
    #nextId;
    #frameBytes = 0;
    cursor = "";
    retry;
    constructor(limit = 1048576, cursor = "") {
      this.limit = limit;
      this.cursor = cursor;
    }
    push(bytes, eof = false) {
      this.#text += this.#decoder.decode(bytes, { stream: !eof });
      const events = [];
      while (true) {
        const m = /[\r\n]/.exec(this.#text);
        if (!m) break;
        const index = m.index;
        if (this.#text[index] === "\r" && index === this.#text.length - 1 && !eof) break;
        const end = index + (this.#text[index] === "\r" && this.#text[index + 1] === "\n" ? 2 : 1), line = this.#text.slice(0, index);
        this.#text = this.#text.slice(end);
        this.#frameBytes += new TextEncoder().encode(line).length + end - index;
        if (this.#frameBytes > this.limit) throw fault("TOO_LARGE");
        if (!line) {
          if (this.#nextId !== void 0) this.cursor = this.#nextId;
          if (this.#data.length) events.push({ type: this.#type || "message", data: this.#data.join("\n"), lastEventId: this.cursor });
          this.#data = [];
          this.#type = "";
          this.#nextId = void 0;
          this.#frameBytes = 0;
          continue;
        }
        if (line.startsWith(":")) continue;
        const colon = line.indexOf(":"), key = colon < 0 ? line : line.slice(0, colon);
        let value = colon < 0 ? "" : line.slice(colon + 1);
        if (value.startsWith(" ")) value = value.slice(1);
        if (key === "data") this.#data.push(value);
        else if (key === "event") this.#type = value;
        else if (key === "id" && !value.includes("\0")) this.#nextId = value;
        else if (key === "retry" && /^\d+$/.test(value) && Number.isSafeInteger(+value)) this.retry = +value;
      }
      if (this.#frameBytes + new TextEncoder().encode(this.#text).length > this.limit) throw fault("TOO_LARGE");
      if (eof) {
        this.#text = "";
        this.#data = [];
        this.#nextId = void 0;
        this.#frameBytes = 0;
      }
      return events;
    }
  };
  async function connectWorkspace(invoke, routePolicy = rendererCapability.routePolicies[0]) {
    if (typeof invoke !== "function") throw fault("UPGRADE_REQUIRED");
    let sequence = 0, active = true, context;
    const pending = /* @__PURE__ */ new Map();
    const hello = await invoke({ v: 1, id: "hello", op: "hello", args: { rendererProtocol: 1, routePolicy } });
    if (hello?.v !== 1 || hello.id !== "hello" || hello.ok !== true || hello.result?.protocol !== 1 || hello.result.routePolicy !== routePolicy || !opaque(hello.context) || hello.result.session?.kind !== "session" || hello.result.session.id !== hello.context || !Array.isArray(hello.result.operations)) throw fault("UPGRADE_REQUIRED");
    const listed = hello.result.operations;
    if (listed.length > 64 || listed.some((op) => typeof op !== "string" || !/^[a-z.]{1,32}$/.test(op)) || new Set(listed).size !== listed.length || !listed.includes("request") || !listed.includes("cancel")) throw fault("UPGRADE_REQUIRED");
    if (!object(hello.result.limits) || Object.entries(LIMIT_CAPS).some(([key, max]) => !cap(hello.result.limits[key], max))) throw fault("UPGRADE_REQUIRED");
    context = hello.context;
    const operations = new Set(listed), limits = Object.freeze({ ...hello.result.limits });
    function sendCancel(requestId) {
      try {
        Promise.resolve(invoke({ v: 1, id: "cancel" + ++sequence, context, op: "cancel", args: { requestId } })).catch(() => {
        });
      } catch {
      }
    }
    function freeze() {
      active = false;
      for (const interrupt of pending.values()) interrupt("SESSION_ENDED");
    }
    async function call(op, args = {}, signal) {
      if (!active) throw fault("SESSION_ENDED");
      if (!operations.has(op)) throw fault("UNSUPPORTED_OPERATION");
      if (signal?.aborted) throw fault("CANCELLED");
      const id = "r" + ++sequence;
      let rejectLocal, cancelSent = false;
      const interrupted = new Promise((_, reject) => {
        rejectLocal = reject;
      });
      const interrupt = (code) => {
        if (!cancelSent) {
          cancelSent = true;
          rejectLocal(fault(code));
          sendCancel(id);
        }
      };
      pending.set(id, interrupt);
      const abort = () => interrupt("CANCELLED");
      signal?.addEventListener("abort", abort, { once: true });
      const timeout = setTimeout(() => interrupt("NETWORK_FAILURE"), limits.requestTimeoutMs);
      try {
        const original = Promise.resolve().then(() => {
          if (!active) throw fault("SESSION_ENDED");
          if (signal?.aborted) throw fault("CANCELLED");
          return invoke({ v: 1, id, context, op, args });
        });
        const r = await Promise.race([original, interrupted]);
        if (!active) throw fault("SESSION_ENDED");
        if (signal?.aborted) throw fault("CANCELLED");
        if (!r || r.id !== id || r.v !== 1) throw fault("INVALID_RESPONSE");
        if (!r.ok) {
          if (r.error?.code === "SESSION_ENDED" || r.error?.code === "STALE_CONTEXT") freeze();
          const error = fault(typeof r.error?.code === "string" && /^[A-Z_]{1,64}$/.test(r.error.code) ? r.error.code : "INVALID_RESPONSE");
          if (Number.isInteger(r.error?.httpStatus) && r.error.httpStatus >= 400 && r.error.httpStatus <= 599) error.httpStatus = r.error.httpStatus;
          throw error;
        }
        if (r.ok !== true) throw fault("INVALID_RESPONSE");
        if (r.context !== context) {
          freeze();
          throw fault("STALE_CONTEXT");
        }
        if (!object(r.result)) throw fault("INVALID_RESPONSE");
        return r.result;
      } finally {
        clearTimeout(timeout);
        pending.delete(id);
        signal?.removeEventListener("abort", abort);
      }
    }
    function response(r) {
      if (!Number.isInteger(r.status) || r.status < 200 || r.status > 599) throw fault("INVALID_RESPONSE");
      const bytes = decode(r.bodyBase64, limits.responseBytes);
      const noBody = [204, 205, 304].includes(r.status);
      if (noBody && bytes.length) throw fault("INVALID_RESPONSE");
      return new Response(noBody ? null : bytes, { status: r.status, headers: r.headers });
    }
    function suppress(op, args) {
      void call(op, args).catch(() => {
      });
    }
    function cursorValue(value) {
      if (typeof value !== "string" || value !== "" && !/^[A-Za-z0-9:_-]{1,128}$/.test(value)) throw fault("INVALID_REQUEST");
      return value;
    }
    function validRead(p, expected) {
      if (!Number.isSafeInteger(p.sequence) || p.sequence !== expected || typeof p.eof !== "boolean") throw fault("INVALID_RESPONSE");
      return decode(p.bytesBase64, limits.chunkBytes);
    }
    return {
      capability: { ...rendererCapability, routePolicy, operations: [...operations] },
      session: hello.result.session,
      limits,
      async fetch(target, init = {}) {
        if (typeof target !== "string" || !target.startsWith("/api/")) throw fault("FORBIDDEN_ROUTE");
        const method = (init.method || "GET").toUpperCase(), headers = Object.fromEntries(new Headers(init.headers));
        let body;
        if (init.body !== void 0 && init.body !== null) {
          if (typeof init.body !== "string") throw fault("UNSUPPORTED_MEDIA_TYPE");
          body = new TextEncoder().encode(init.body);
        }
        if (method === "POST") {
          headers["content-type"] ||= "application/json";
          body ??= new TextEncoder().encode("{}");
        }
        if (body && body.length > limits.requestBytes) throw fault("TOO_LARGE");
        const r = await call("request", { method, path: target, headers, ...body ? { bodyBase64: encode(body) } : {} }, init.signal);
        return response(r);
      },
      async events(lastEventId = "") {
        cursorValue(lastEventId);
        const r = await call("events.open", { path: "/api/events?screens=off&frames=thread&window=1", ...lastEventId ? { lastEventId } : {} });
        if (!opaque(r.stream) || r.contentType !== "text/event-stream") throw fault("INVALID_RESPONSE");
        const decoder = new SseDecoder(limits.sseFrameBytes, lastEventId);
        let closed = false, reading = false, nextSequence = 0;
        return {
          get cursor() {
            return decoder.cursor;
          },
          async read(waitMs = 1e3) {
            if (closed) throw fault("CANCELLED");
            if (reading) throw fault("BUSY");
            if (!Number.isInteger(waitMs) || waitMs < 0 || waitMs > 15e3) throw fault("INVALID_REQUEST");
            reading = true;
            try {
              const p = await call("events.read", { stream: r.stream, maxBytes: limits.chunkBytes, waitMs });
              if (closed) throw fault("CANCELLED");
              if (p.stream !== r.stream || typeof p.timedOut !== "boolean") throw fault("INVALID_RESPONSE");
              const bytes = validRead(p, nextSequence);
              if (p.timedOut && (bytes.length > 0 || p.eof)) throw fault("INVALID_RESPONSE");
              const events = decoder.push(bytes, p.eof);
              nextSequence++;
              return { events, eof: p.eof, timedOut: p.timedOut };
            } catch (e) {
              closed = true;
              suppress("events.close", { stream: r.stream });
              throw e;
            } finally {
              reading = false;
            }
          },
          async close() {
            if (!closed) {
              closed = true;
              await call("events.close", { stream: r.stream });
            }
          }
        };
      },
      async upload(path, contentType, bytes, signal) {
        if (!(bytes instanceof Uint8Array) || bytes.length > limits.fileBytes) throw fault("TOO_LARGE");
        const r = await call("upload.open", { path, contentType, byteCount: bytes.length }, signal);
        let finished = false;
        if (!opaque(r.transfer)) throw fault("INVALID_RESPONSE");
        try {
          let seq = 0;
          for (let pos = 0; pos < bytes.length; pos += limits.chunkBytes) {
            const end = Math.min(pos + limits.chunkBytes, bytes.length);
            const ack = await call("upload.write", { transfer: r.transfer, sequence: seq, bytesBase64: encode(bytes.subarray(pos, end)) }, signal);
            if (ack.nextSequence !== seq + 1 || ack.acceptedBytes !== end) throw fault("INVALID_RESPONSE");
            seq++;
          }
          const out = await call("upload.finish", { transfer: r.transfer }, signal);
          const res = response({ ...out, headers: { "content-type": "application/json" } });
          finished = true;
          return res;
        } finally {
          if (!finished) await call("transfer.cancel", { transfer: r.transfer }).catch(() => {
          });
        }
      },
      async download(args, signal) {
        const r = await call("download.open", args, signal);
        if (!opaque(r.transfer)) throw fault("INVALID_RESPONSE");
        if (typeof r.filename !== "string" || !r.filename || new TextEncoder().encode(r.filename).length > 255 || /[\\/\x00-\x1f\x7f-\x9f]/.test(r.filename) || [".", ".."].includes(r.filename) || typeof r.contentType !== "string" || !r.contentType || r.contentType.length > 128 || /[\x00-\x1f\x7f]/.test(r.contentType)) {
          suppress("transfer.cancel", { transfer: r.transfer });
          throw fault("INVALID_RESPONSE");
        }
        if (r.byteCount !== null && (!Number.isSafeInteger(r.byteCount) || r.byteCount < 0 || r.byteCount > limits.fileBytes)) {
          suppress("transfer.cancel", { transfer: r.transfer });
          throw fault("INVALID_RESPONSE");
        }
        let closed = false, reading = false, nextSequence = 0, receivedBytes = 0;
        const abort = () => {
          closed = true;
          suppress("transfer.cancel", { transfer: r.transfer });
        };
        signal?.addEventListener("abort", abort, { once: true });
        if (signal?.aborted) {
          abort();
          throw fault("CANCELLED");
        }
        return {
          ...r,
          async read() {
            if (closed) throw fault("CANCELLED");
            if (reading) throw fault("BUSY");
            reading = true;
            try {
              const p = await call("download.read", { transfer: r.transfer, maxBytes: limits.chunkBytes }, signal);
              if (closed) throw fault("CANCELLED");
              const bytes = validRead(p, nextSequence), total = receivedBytes + bytes.length;
              if (total > limits.fileBytes) throw fault("TOO_LARGE");
              if (r.byteCount !== null && (total > r.byteCount || p.eof && total !== r.byteCount)) throw fault("INVALID_RESPONSE");
              receivedBytes = total;
              nextSequence++;
              return { ...p, bytes };
            } catch (e) {
              closed = true;
              signal?.removeEventListener("abort", abort);
              suppress("transfer.cancel", { transfer: r.transfer });
              throw e;
            } finally {
              reading = false;
            }
          },
          async close() {
            signal?.removeEventListener("abort", abort);
            if (!closed) {
              closed = true;
              await call("transfer.cancel", { transfer: r.transfer });
            }
          }
        };
      },
      async logout() {
        try {
          return await call("logout");
        } finally {
          freeze();
        }
      },
      freeze
    };
  }

  // file-fetch.mjs
  var fault2 = (code) => Object.assign(new Error(code), { code });
  async function boundedBody(body, limit, signal) {
    if (signal?.aborted) throw fault2("CANCELLED");
    if (body instanceof Blob) {
      if (body.size > limit) throw fault2("TOO_LARGE");
      body = body.stream();
    }
    if (body instanceof ReadableStream) {
      const reader = body.getReader(), parts = [];
      let length = 0;
      const abort = () => void reader.cancel().catch(() => {
      });
      signal?.addEventListener("abort", abort, { once: true });
      try {
        while (true) {
          if (signal?.aborted) throw fault2("CANCELLED");
          const part = await reader.read();
          if (signal?.aborted) throw fault2("CANCELLED");
          if (part.done) break;
          if (!(part.value instanceof Uint8Array)) throw fault2("INVALID_REQUEST");
          length += part.value.byteLength;
          if (length > limit) throw fault2("TOO_LARGE");
          parts.push(part.value);
        }
      } finally {
        signal?.removeEventListener("abort", abort);
        await reader.cancel().catch(() => {
        });
      }
      const bytes2 = new Uint8Array(length);
      let offset = 0;
      for (const part of parts) {
        bytes2.set(part, offset);
        offset += part.length;
      }
      return bytes2;
    }
    const bytes = typeof body === "string" ? new TextEncoder().encode(body) : body instanceof ArrayBuffer ? new Uint8Array(body) : ArrayBuffer.isView(body) ? new Uint8Array(body.buffer, body.byteOffset, body.byteLength) : null;
    if (!bytes) throw fault2("UNSUPPORTED_MEDIA_TYPE");
    if (bytes.length > limit) throw fault2("TOO_LARGE");
    return bytes;
  }
  async function fileFetch(client, url, { method, headers, body, signal }) {
    const download = url.pathname.match(/^\/api\/threads\/([A-Za-z0-9_-]{1,128})\/messages\/([A-Za-z0-9_-]{1,128})\/file$/);
    if (url.pathname !== "/api/files" && !download) return;
    if (method !== "POST" || download && url.search) throw fault2("FORBIDDEN_ROUTE");
    if ([...headers.keys()].some((k) => !["content-type", "accept"].includes(k))) throw fault2("INVALID_REQUEST");
    if (!download) {
      const bytes = await boundedBody(body, client.limits.fileBytes, signal);
      return client.upload(url.pathname + url.search, headers.get("content-type"), bytes, signal);
    }
    if (!/^application\/json(?:[ \t]*;[ \t]*charset[ \t]*=[ \t]*utf-8)?$/i.test(headers.get("content-type") ?? "")) throw fault2("UNSUPPORTED_MEDIA_TYPE");
    let args;
    try {
      args = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(await boundedBody(body, client.limits.requestBytes, signal)));
    } catch (e) {
      if (e.code) throw e;
      throw fault2("INVALID_REQUEST");
    }
    if (!args || typeof args !== "object" || Array.isArray(args) || typeof args.path !== "string") throw fault2("INVALID_REQUEST");
    if (Object.keys(args).some((k) => k !== "path")) throw fault2("UNSUPPORTED_OPERATION");
    let transfer;
    try {
      transfer = await client.download({ threadId: download[1], messageId: download[2], reference: args.path }, signal);
    } catch (e) {
      if (e.code === "DOWNLOAD_REFUSED" && e.httpStatus) {
        return new Response(JSON.stringify({ error: "File download refused", code: e.code }), { status: e.httpStatus, headers: { "content-type": "application/json" } });
      }
      throw e;
    }
    const outputHeaders = new Headers({ "content-type": transfer.contentType, "x-content-type-options": "nosniff", "cache-control": "private, no-store" });
    outputHeaders.set("content-disposition", "attachment; filename*=UTF-8''" + encodeURIComponent(transfer.filename).replace(/[!'()*]/g, (c) => "%" + c.charCodeAt(0).toString(16).toUpperCase()));
    if (transfer.byteCount !== null) outputHeaders.set("content-length", String(transfer.byteCount));
    const stream = new ReadableStream({
      async pull(controller) {
        try {
          const part = await transfer.read();
          if (part.bytes.length) controller.enqueue(part.bytes);
          if (part.eof) {
            controller.close();
            await transfer.close();
          }
        } catch (e) {
          controller.error(e);
          await transfer.close().catch(() => {
          });
        }
      },
      cancel() {
        return transfer.close();
      }
    }, { highWaterMark: 0 });
    return new Response(stream, { status: 200, headers: outputHeaders });
  }

  // bootstrap.mjs
  var fault3 = (code) => Object.assign(new Error(code), { code });
  var json = (value) => new Response(JSON.stringify(value), { status: 200, headers: { "content-type": "application/json" } });
  var controls = /[\x00-\x1f\x7f]/;
  var ended = (error) => ["SESSION_ENDED", "STALE_CONTEXT", "ENVIRONMENT_CHANGED"].includes(error?.code);
  async function bootstrapNativeWorkspace({ invoke, loadApp, realm = globalThis }) {
    if (typeof loadApp !== "function" || realm.location.protocol !== "https:") throw fault3("UPGRADE_REQUIRED");
    const origin = realm.location.origin;
    let active = true, client;
    const streams = /* @__PURE__ */ new Set();
    let streamBarrier = Promise.resolve();
    const denied = () => {
      throw fault3(active ? "UNSUPPORTED_OPERATION" : "SESSION_ENDED");
    };
    const ready = connectWorkspace(invoke);
    realm.fetch = async (input, init = {}) => {
      if (!active) throw fault3("SESSION_ENDED");
      await ready;
      if (!active) throw fault3("SESSION_ENDED");
      const request = input instanceof realm.Request ? input : null;
      const raw = request ? request.url : String(input);
      if (controls.test(raw) || raw.includes("\\")) throw fault3("FORBIDDEN_ROUTE");
      const rawPath = raw.replace(/^[a-z][a-z0-9+.-]*:\/\/[^/]*/i, "").split(/[?#]/, 1)[0];
      if (rawPath.split("/").some((segment) => /^(?:\.|%2e){1,2}$/i.test(segment))) throw fault3("FORBIDDEN_ROUTE");
      const url = new URL(raw, origin);
      if (url.origin !== origin || url.username || url.password || url.hash || !url.pathname.startsWith("/api/")) throw fault3("FORBIDDEN_ROUTE");
      const method = (init.method ?? request?.method ?? "GET").toUpperCase();
      const headers = new Headers(init.headers ?? request?.headers);
      if (headers.has("authorization") || headers.has("cookie")) throw fault3("INVALID_REQUEST");
      const background = headers.get("x-omb-background");
      if (background !== null && background !== "1") throw fault3("INVALID_REQUEST");
      headers.delete("x-omb-background");
      let headerBytes = 0;
      for (const [name, value] of headers) {
        if (!["accept", "content-type", "if-match", "if-none-match"].includes(name) || /[\x00-\x08\x0a-\x1f\x7f]/.test(value)) throw fault3("INVALID_REQUEST");
        const bytes = new TextEncoder().encode(value).length;
        headerBytes += name.length + bytes;
        if (bytes > 2048 || headerBytes > 4096) throw fault3("TOO_LARGE");
      }
      if (method === "GET" && headers.get("content-type")?.toLowerCase() === "application/json") headers.delete("content-type");
      let body = init.body;
      const signal = init.signal ?? request?.signal;
      if (signal?.aborted) throw fault3("CANCELLED");
      try {
        const file = await fileFetch(client, url, { method, headers, body: body ?? request?.clone().body, signal });
        if (file) return file;
      } catch (error) {
        if (ended(error)) retire();
        throw error;
      }
      if (body === void 0 && request?.body) {
        body = new TextDecoder("utf-8", { fatal: true }).decode(await boundedBody(request.clone().body, client.limits.requestBytes, signal));
      }
      if (signal?.aborted) throw fault3("CANCELLED");
      if (method === "GET" && url.pathname === "/api/auth/session" && !url.search) {
        if (body !== void 0 && body !== null) throw fault3("INVALID_REQUEST");
        return json(client.session);
      }
      if (method === "POST" && url.pathname === "/api/auth/logout" && !url.search) {
        if (body !== void 0 && body !== null && body !== "{}") throw fault3("INVALID_REQUEST");
        try {
          return json(await client.logout());
        } finally {
          retire();
        }
      }
      try {
        return await client.fetch(url.pathname + url.search, { method, headers, body, signal });
      } catch (error) {
        if (ended(error)) retire();
        throw error;
      }
    };
    realm.XMLHttpRequest = class {
      constructor() {
        denied();
      }
    };
    realm.WebSocket = class {
      constructor() {
        denied();
      }
    };
    if (realm.navigator) Object.defineProperty(realm.navigator, "sendBeacon", { configurable: true, value: denied });
    class NativeEvents extends realm.EventTarget {
      static CONNECTING = 0;
      static OPEN = 1;
      static CLOSED = 2;
      CONNECTING = 0;
      OPEN = 1;
      CLOSED = 2;
      readyState = 0;
      withCredentials = false;
      onopen = null;
      onmessage = null;
      onerror = null;
      #closed = false;
      #stream;
      #completion;
      constructor(input, options = {}) {
        super();
        if (!active) throw fault3("SESSION_ENDED");
        const raw = String(input);
        if (controls.test(raw) || raw.includes("\\")) throw fault3("FORBIDDEN_ROUTE");
        const url = new URL(raw, origin);
        if (url.origin !== origin || url.username || url.password || url.hash || url.pathname !== "/api/events" || options.withCredentials) throw fault3("FORBIDDEN_ROUTE");
        const params = url.searchParams, keys = /* @__PURE__ */ new Set();
        for (const [key] of params) {
          if (keys.has(key) || !["screens", "window", "frames", "since"].includes(key)) throw fault3("FORBIDDEN_ROUTE");
          keys.add(key);
        }
        if (params.get("screens") !== "off" || params.get("frames") !== "thread" || params.get("window") !== "1") throw fault3("UNSUPPORTED_OPERATION");
        const cursor = params.get("since") ?? "";
        if (cursor && !/^[A-Za-z0-9:_-]{1,128}$/.test(cursor)) throw fault3("INVALID_REQUEST");
        this.url = url.href;
        streams.add(this);
        const previous = streamBarrier;
        this.#completion = this.#run(previous, cursor);
        streamBarrier = this.#completion.catch(() => {
        });
      }
      #emit(type, event = new Event(type)) {
        this.dispatchEvent(event);
        const handler = this["on" + type];
        if (typeof handler === "function") handler.call(this, event);
      }
      async #run(previous, cursor) {
        try {
          await previous;
          await ready;
          if (this.#closed || !active) return;
          this.#stream = await client.events(cursor);
          if (this.#closed || !active) return;
          this.readyState = 1;
          this.#emit("open");
          while (!this.#closed && active) {
            const part = await this.#stream.read(1e3);
            if (this.#closed || !active) break;
            for (const event of part.events) {
              if (this.#closed || !active) break;
              this.#emit(event.type, new realm.MessageEvent(event.type, { data: event.data, lastEventId: event.lastEventId, origin }));
            }
            if (part.eof) throw fault3("NETWORK_FAILURE");
          }
        } catch (error) {
          if (ended(error)) retire();
          if (!this.#closed && active) {
            this.readyState = 2;
            this.#emit("error");
          }
        } finally {
          this.#closed = true;
          this.readyState = 2;
          streams.delete(this);
          await this.#stream?.close().catch(() => {
          });
        }
      }
      close() {
        this.#closed = true;
        this.readyState = 2;
        void this.#stream?.close().catch(() => {
        });
      }
    }
    realm.EventSource = NativeEvents;
    function retire() {
      if (!active) return;
      active = false;
      for (const stream of streams) stream.close();
      client?.freeze();
    }
    realm.addEventListener("pagehide", retire, { once: true });
    try {
      client = await ready;
      if (!active) {
        client.freeze();
        throw fault3("SESSION_ENDED");
      }
      const result = await loadApp();
      return { client, result, retire, capability: { fullWorkspace: false, revision: "20261201-bootstrap-1" } };
    } catch (error) {
      retire();
      throw error;
    }
  }
  return __toCommonJS(bootstrap_exports);
})();
