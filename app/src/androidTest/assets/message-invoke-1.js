var WorkspaceMessageCandidate = (() => {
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

  // frontend/native/message-invoke.mjs
  var message_invoke_exports = {};
  __export(message_invoke_exports, {
    createMessageInvoke: () => createMessageInvoke,
    messageEnvelopeLimits: () => messageEnvelopeLimits,
    messageInvokeCapability: () => messageInvokeCapability
  });
  var messageInvokeCapability = Object.freeze({ revision: "20261201-message-invoke-1", protocol: 1, fullWorkspace: false });
  var messageEnvelopeLimits = Object.freeze({ inputBytes: 2097152, outputBytes: 4 * Math.ceil(2097152 / 3) + 16384, requests: 8, controls: 4 });
  var owners = /* @__PURE__ */ new WeakMap();
  var controls = /* @__PURE__ */ new Set(["cancel", "events.close", "transfer.cancel", "logout"]);
  var fault = (code) => Object.assign(new Error(code), { code });
  var object = (x) => x !== null && typeof x === "object" && !Array.isArray(x);
  var opaque = (x) => typeof x === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(x);
  var idOK = (x) => typeof x === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(x);
  var policy = "woow.native-workspace.core.v1.2";
  var caps = { requestBytes: 1048576, responseBytes: 2097152, chunkBytes: 65536, fileBytes: 104857600, sseFrameBytes: 1048576, requestTimeoutMs: 3e4 };
  var fits = (text, limit) => text.length <= limit && new TextEncoder().encode(text).length <= limit;
  function createMessageInvoke(port, { realm = globalThis, timeoutMs = 3e4 } = {}) {
    if (!port || typeof port.postMessage !== "function" || typeof realm.crypto?.randomUUID !== "function") throw fault("UPGRADE_REQUIRED");
    if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 3e4) throw fault("INVALID_REQUEST");
    if (owners.has(port) || port.onmessage != null) throw fault("BUSY");
    const prefix = "w" + realm.crypto.randomUUID().replaceAll("-", "");
    const post = port.postMessage.bind(port), pending = /* @__PURE__ */ new Map(), callerIDs = /* @__PURE__ */ new Map();
    let phase = "new", context, operations, sequence = 0, deadlineMs = timeoutMs;
    function nextID() {
      if (sequence >= Number.MAX_SAFE_INTEGER) {
        retire("SESSION_ENDED");
        throw fault("SESSION_ENDED");
      }
      return prefix + (++sequence).toString(36);
    }
    function release(entry) {
      pending.delete(entry.wireID);
      if (callerIDs.get(entry.callerID) === entry) callerIDs.delete(entry.callerID);
      clearTimeout(entry.timer);
      entry.signal?.removeEventListener("abort", entry.abort);
    }
    function cleanup(entry) {
      if (entry.cancelSent || entry.control || entry.op === "hello" || !context) return;
      entry.cancelSent = true;
      try {
        post(JSON.stringify({ v: 1, id: nextID(), context, op: "cancel", args: { requestId: entry.wireID } }));
      } catch {
      }
    }
    function retire(code = "SESSION_ENDED") {
      if (phase === "closed") return;
      phase = "closed";
      for (const entry of [...pending.values()]) {
        cleanup(entry);
        release(entry);
        entry.reject(fault(code));
      }
      realm.removeEventListener?.("pagehide", pagehide);
      if (port.onmessage === receive) port.onmessage = null;
      owners.delete(port);
    }
    function pagehide() {
      retire();
    }
    function receive(event) {
      if (phase === "closed") return;
      const text = event?.data;
      if (typeof text !== "string") {
        retire("INVALID_RESPONSE");
        return;
      }
      if (!fits(text, messageEnvelopeLimits.outputBytes)) {
        retire("TOO_LARGE");
        return;
      }
      let reply;
      try {
        reply = JSON.parse(text);
      } catch {
        retire("INVALID_RESPONSE");
        return;
      }
      if (!object(reply) || !idOK(reply.id)) {
        retire("INVALID_RESPONSE");
        return;
      }
      const entry = pending.get(reply.id);
      if (!entry) return;
      if (reply.v !== 1 || typeof reply.ok !== "boolean") {
        retire("INVALID_RESPONSE");
        return;
      }
      if (entry.op === "hello") {
        if (reply.ok) {
          const h = reply.result;
          if (!opaque(reply.context) || !object(h) || h.protocol !== 1 || h.routePolicy !== policy || h.session?.kind !== "session" || h.session.id !== reply.context || !Array.isArray(h.operations) || h.operations.length > 64 || h.operations.some((op) => typeof op !== "string" || !/^[a-z.]{1,32}$/.test(op)) || new Set(h.operations).size !== h.operations.length || !h.operations.includes("request") || !h.operations.includes("cancel") || !object(h.limits) || Object.entries(caps).some(([k, max]) => !Number.isSafeInteger(h.limits[k]) || h.limits[k] < 1 || h.limits[k] > max)) {
            retire("UPGRADE_REQUIRED");
            return;
          }
          context = reply.context;
          operations = new Set(h.operations);
          deadlineMs = Math.min(timeoutMs, h.limits.requestTimeoutMs);
          phase = "active";
        }
      } else if ((reply.ok || reply.context !== void 0) && reply.context !== entry.context) {
        retire("STALE_CONTEXT");
        return;
      }
      if (reply.ok && !object(reply.result)) {
        retire("INVALID_RESPONSE");
        return;
      }
      if (!reply.ok && (!object(reply.error) || typeof reply.error.code !== "string" || !/^[A-Z_]{1,64}$/.test(reply.error.code))) {
        retire("INVALID_RESPONSE");
        return;
      }
      release(entry);
      entry.resolve({ ...reply, id: entry.callerID });
      if (entry.op === "hello" && !reply.ok) retire("UPGRADE_REQUIRED");
      if (!reply.ok && ["SESSION_ENDED", "STALE_CONTEXT", "ENVIRONMENT_CHANGED"].includes(reply.error.code)) retire(reply.error.code);
      if (entry.op === "logout") retire();
    }
    async function invoke(envelope, { signal } = {}) {
      if (phase === "closed") throw fault("SESSION_ENDED");
      if (signal?.aborted) throw fault("CANCELLED");
      if (!object(envelope) || envelope.v !== 1 || !idOK(envelope.id) || typeof envelope.op !== "string" || !/^[a-z.]{1,32}$/.test(envelope.op) || !object(envelope.args)) throw fault("INVALID_REQUEST");
      const { id, op } = envelope;
      if (op === "hello") {
        if (phase !== "new" || envelope.context !== void 0 || envelope.args.rendererProtocol !== 1 || envelope.args.routePolicy !== policy) throw fault("UPGRADE_REQUIRED");
      } else {
        if (phase !== "active") throw fault("UPGRADE_REQUIRED");
        if (envelope.context !== context) throw fault("STALE_CONTEXT");
        if (!operations.has(op)) throw fault("UNSUPPORTED_OPERATION");
      }
      const control = controls.has(op);
      if (callerIDs.has(id) || [...pending.values()].filter((p) => p.control === control).length >= (control ? messageEnvelopeLimits.controls : messageEnvelopeLimits.requests)) throw fault("BUSY");
      let args = envelope.args, target;
      if (op === "cancel") {
        if (!idOK(args.requestId)) throw fault("INVALID_REQUEST");
        target = callerIDs.get(args.requestId);
        args = { ...args, requestId: target?.wireID ?? nextID() };
      }
      const wireID = nextID();
      let text;
      try {
        text = JSON.stringify({ ...envelope, id: wireID, args });
      } catch {
        throw fault("INVALID_REQUEST");
      }
      if (typeof text !== "string") throw fault("INVALID_REQUEST");
      if (!fits(text, messageEnvelopeLimits.inputBytes)) throw fault("TOO_LARGE");
      if (op === "hello") phase = "hello-pending";
      return new Promise((resolve, reject) => {
        const entry = { wireID, callerID: id, context, op, control, resolve, reject, signal, cancelSent: false };
        const interrupt = (code) => {
          if (!pending.has(wireID)) return;
          cleanup(entry);
          release(entry);
          reject(fault(code));
          if (op === "hello" || op === "logout") retire(code);
        };
        entry.abort = () => interrupt("CANCELLED");
        entry.timer = setTimeout(() => interrupt("NETWORK_FAILURE"), deadlineMs);
        pending.set(wireID, entry);
        callerIDs.set(id, entry);
        signal?.addEventListener("abort", entry.abort, { once: true });
        try {
          post(text);
          if (target) target.cancelSent = true;
        } catch {
          interrupt("NETWORK_FAILURE");
        }
      });
    }
    owners.set(port, true);
    port.onmessage = receive;
    realm.addEventListener?.("pagehide", pagehide, { once: true });
    return Object.freeze({ invoke, freeze: () => retire(), capability: messageInvokeCapability });
  }
  return __toCommonJS(message_invoke_exports);
})();
