// Pure JS check of the page scripts WebClipboardScripts and WebGeolocationScripts build through WebFrameGuard
// (G7, F5, G5): a page must not reach the native navigator.clipboard readers or navigator.geolocation through a
// blank frame or window it opens itself, the patch can run again on the same window, and what it replaces stays
// locked. The scripts are read from the Swift sources and run against a small fake DOM, one node:vm context per
// window, so every frame has its own realm as in WebKit. Initial empty documents get no user scripts, as in WebKit.
// This does not prove WebKit's behaviour; WebPageClipboardTests does that on the runner.
//
//   node ios/scripts/test_web_frame_guard.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import vm from 'node:vm';

const app = join(dirname(fileURLToPath(import.meta.url)), '..', 'Sources', 'App');
const read = (name) => readFileSync(join(app, name), 'utf8');

/** The first Swift multi-line string literal after `anchor`, with the closing delimiter's indentation removed. */
function literalAfter(text, anchor) {
  const at = text.indexOf(anchor);
  assert.notEqual(at, -1, `missing ${anchor}`);
  const open = text.indexOf('"""\n', at);
  const lines = text.slice(open + 4).split('\n');
  const close = lines.findIndex((line) => /^\s*"""/.test(line));
  const indent = lines[close].match(/^\s*/)[0];
  return lines.slice(0, close).map((line) => (line.startsWith(indent) ? line.slice(indent.length) : line.trimStart())).join('\n');
}

/** Swift interpolation, for the few names the scripts use; any other backslash is a test failure. */
function interpolate(literal, values) {
  const out = literal.replace(/\\\(([A-Za-z]+)\)/g, (_, name) => {
    assert.ok(name in values, `unknown interpolation ${name}`);
    return values[name];
  });
  assert.ok(!out.includes('\\'), 'the scripts carry no Swift escapes');
  return out;
}

const guardSwift = read('WebFrameGuard.swift');
const clipSwift = read('WebClipboardScripts.swift');
const geoSwift = read('WebGeolocationScripts.swift');
const guard = (patch) => interpolate(literalAfter(guardSwift, 'static func script(patch: String) -> String {'), { patch });
const botHandlerName = geoSwift.match(/botHandlerName = "([A-Za-z]+)"/)[1];
const geoPatch = (ask) => interpolate(literalAfter(geoSwift, 'private static func install(ask: String)'), { ask });
const scripts = {
  clipboard: guard(literalAfter(clipSwift, 'static let readDenialPatch = ')),
  geoDenial: guard(geoPatch(literalAfter(geoSwift, 'static func denyAll()'))),
  geoBridge: guard(geoPatch(interpolate(literalAfter(geoSwift, 'static func botBridge()'), { botHandlerName }))),
};

// The fake platform, evaluated inside each realm. `host` is the test's side: browsing contexts, logs, the parser.
const platform = `(function (host) {
  'use strict';
  var g = globalThis;
  g.window = g; g.frames = g;
  var state = host.state;
  function own(node) { return state.get(node); }
  class DOMException extends Error { constructor(message, name) { super(message); this.name = name; } }
  class EventTarget {
    addEventListener(type, fn) { (own(this).listeners).push([type, fn]); }
  }
  class Node extends EventTarget {
    constructor() { super(); host.init(this, '', null); }
    appendChild(child) { return this.insertBefore(child, null); }
    insertBefore(child, before) { host.insert(this, child, before); return child; }
    replaceChild(child, old) { host.insert(this, child, old); host.remove(old); return old; }
  }
  class CharacterData extends Node {}
  class DocumentFragment extends Node { append() { for (var n of arguments) this.appendChild(n); } }
  class ShadowRoot extends DocumentFragment {}
  class Element extends Node {
    get localName() { return own(this).tag; }
    append() { for (var n of arguments) this.appendChild(n); }
    after(n) { own(this).parent.insertBefore(n, null); }
    set innerHTML(markup) {
      for (var c of own(this).children.slice()) host.remove(c);
      var tags = String(markup).match(/<([a-z]+)/g) || [];
      for (var t of tags) host.insert(this, host.make(this.ownerDocument, t.slice(1)), null);
    }
    get innerHTML() { return ''; }
    get ownerDocument() { return own(this).doc; }
  }
  class HTMLElement extends Element {}
  function frameGetters(C) {
    Object.defineProperty(C.prototype, 'contentWindow', { configurable: true, enumerable: true,
      get: function () { if (!host.isElement(this)) throw new TypeError('Illegal'); return host.contentWindow(this, g); } });
    Object.defineProperty(C.prototype, 'contentDocument', { configurable: true, enumerable: true,
      get: function () { if (!host.isElement(this)) throw new TypeError('Illegal'); return host.contentDocument(this, g); } });
  }
  class HTMLIFrameElement extends HTMLElement {}
  class HTMLFrameElement extends HTMLElement {}
  class HTMLObjectElement extends HTMLElement {}
  frameGetters(HTMLIFrameElement); frameGetters(HTMLFrameElement); frameGetters(HTMLObjectElement);
  class HTMLCollection { get length() { return own(this).items().length; } }
  class Document extends Node {
    createElement(tag) { return host.make(this, String(tag)); }
    createElementNS(ns, tag) { return host.make(this, String(tag)); }
    getElementsByTagName(tag) {
      var list = new HTMLCollection(), doc = this;
      var proxy = new Proxy(list, { get: function (target, key) {
        if (typeof key === 'string' && /^[0-9]+$/.test(key)) return own(target).items()[Number(key)];
        return Reflect.get(target, key);
      } });
      host.collection(list, proxy, doc, tag);
      return proxy;
    }
    get body() { return own(this).body; }
    get defaultView() { return own(this).view; }
    execCommand(command, ui, value) {
      host.execLog.push(String(command));
      if (command === 'insertHTML') host.insert(own(this).body, host.make(this, 'iframe'), null); // the editor, not a DOM call
      return command === 'paste' ? 'native-paste' : true;
    }
  }
  class Range { insertNode(n) { host.insert(own(this).at, n, null); } }
  class Clipboard {
    readText() { host.nativeReads.push(host.nameOf(g)); return Promise.resolve('secret'); }
    read() { host.nativeReads.push(host.nameOf(g)); return Promise.resolve([]); }
    writeText() { return Promise.resolve(); }
  }
  class Geolocation {
    getCurrentPosition(success) { host.nativeGeo.push(host.nameOf(g)); success({ coords: { latitude: 1 } }); }
    watchPosition(success) { host.nativeGeo.push(host.nameOf(g)); success({ coords: { latitude: 1 } }); return 1; }
    clearWatch() {}
  }
  class Navigator {
    get clipboard() { return own(this).clipboard; }
    get geolocation() { return own(this).geolocation; }
  }
  class MutationObserver {
    constructor(callback) { state.set(this, { callback: callback }); }
    observe(target) { host.observe(target, own(this).callback); }
  }
  var nav = new Navigator();
  host.navigator(nav, new Clipboard(), new Geolocation());
  var doc = new Document();
  Object.assign(g, { DOMException, EventTarget, Node, CharacterData, DocumentFragment, ShadowRoot, Element, HTMLElement,
    HTMLIFrameElement, HTMLFrameElement, HTMLObjectElement, HTMLCollection, Document, Range, MutationObserver,
    Clipboard, Geolocation, Navigator });
  Object.defineProperty(g, 'navigator', { get: function () { return nav; }, configurable: true, enumerable: true });
  Object.defineProperty(g, 'document', { get: function () { return doc; }, configurable: false, enumerable: true });
  Object.defineProperty(g, 'length', { get: function () { return host.frames(g).length; }, configurable: true, enumerable: true });
  Object.defineProperty(g, 'open', { value: function open() { return host.open(g); }, writable: true, configurable: true, enumerable: true });
  g.webkit = { messageHandlers: { ${botHandlerName}: { postMessage: function (m) { return host.bridge(g, m); } } } };
  return { doc: doc, make: function (tag) {
    var C = tag === 'iframe' ? HTMLIFrameElement : tag === 'frame' ? HTMLFrameElement : tag === 'object' ? HTMLObjectElement : HTMLElement;
    var el = Object.create(C.prototype);
    host.init(el, tag, doc);
    return el;
  } };
})`;

/** A tab: the top window plus every frame and window its page opens, each a realm. */
function makeTab({ userScripts = ['clipboard', 'geoDenial'] } = {}) {
  const realms = new Map(); // global -> { name, kit, frames: [], cross, context }
  const elements = new WeakMap(); // element -> { realm (owner), child (frame realm) }
  const state = new WeakMap(); // every realm's nodes, so a getter works across realms as in WebKit
  const host = {
    state,
    init(node, tag, doc) { state.set(node, { listeners: [], children: [], parent: null, tag, doc }); },
    collection(list, proxy, doc, tag) {
      const entry = { items: () => host.descendants(doc).filter((e) => state.get(e).tag === tag) };
      state.set(list, entry); state.set(proxy, entry);
    },
    navigator(nav, clipboard, geolocation) { state.set(nav, { clipboard, geolocation }); },
    nativeReads: [], nativeGeo: [], execLog: [], bridgeCalls: [], crossTouches: 0, observers: [],
    nameOf: (g) => realms.get(g)?.name,
    isElement: (el) => elements.has(el),
    make(doc, tag) {
      const owner = [...realms.values()].find((r) => r.kit.doc === doc);
      const el = owner.kit.make(tag);
      elements.set(el, { owner });
      return el;
    },
    insert(parent, child, before) {
      const ps = stateOf(parent), cs = stateOf(child);
      if (cs.parent) host.remove(child);
      const at = before ? ps.children.indexOf(before) : -1;
      if (at < 0) ps.children.push(child); else ps.children.splice(at, 0, child);
      cs.parent = parent;
      for (const el of [child, ...host.descendants(child)]) connect(el);
      notify(parent);
    },
    remove(child) {
      const cs = stateOf(child);
      if (!cs.parent) return;
      const ps = stateOf(cs.parent);
      ps.children.splice(ps.children.indexOf(child), 1);
      cs.parent = null;
      for (const el of [child, ...host.descendants(child)]) { const e = elements.get(el); if (e) e.child = null; }
    },
    descendants(node) {
      const out = [];
      for (const c of stateOf(node).children) out.push(c, ...host.descendants(c));
      return out;
    },
    frames(g) {
      const realm = realms.get(g);
      return host.descendants(realm.kit.doc).map((el) => elements.get(el)?.child).filter(Boolean);
    },
    contentWindow(el) { const child = elements.get(el)?.child; return child ? windowFor(child) : null; },
    contentDocument(el) { const child = elements.get(el)?.child; return child && !child.cross ? child.kit.doc : null; },
    open(g) { return makeRealm(`${realms.get(g).name}>popup`, false, []).global; },
    bridge(g, message) { host.bridgeCalls.push([realms.get(g).name, message]); return Promise.resolve({ ok: false, code: 1 }); },
    observe(target, callback) { host.observers.push({ target, callback }); },
  };
  function stateOf(node) {
    const s = state.get(node);
    if (!s) throw new Error('unknown node');
    return s;
  }
  function docOf(node) { let n = node; while (stateOf(n).parent) n = stateOf(n).parent; return n; }
  function realmOfDoc(doc) { return [...realms.values()].find((r) => r.kit.doc === doc); }
  function connect(el) {
    const e = elements.get(el);
    if (!e || e.child || !['iframe', 'frame', 'object'].includes(stateOf(el).tag)) return;
    const parent = realmOfDoc(docOf(el));
    if (!parent) return;
    e.child = makeRealm(`${parent.name}>${parent.frameCount++}`, el.__cross === true, []);
    syncIndices(parent);
  }
  function syncIndices(realm) {
    host.frames(realm.global).forEach((child, i) => {
      Object.defineProperty(realm.global, String(i), { get: () => windowFor(child), configurable: true });
    });
  }
  function notify(parent) {
    const doc = docOf(parent);
    const pending = host.observers.filter((o) => o.target === doc);
    for (const realm of realms.values()) if (realm.kit.doc === doc) syncIndices(realm);
    if (pending.length) queueMicrotask(() => pending.forEach((o) => o.callback([])));
  }
  function windowFor(realm) {
    if (!realm.cross) return realm.global;
    return realm.proxy ??= new Proxy({}, new Proxy({}, { get: () => () => { host.crossTouches += 1; throw new Error('SecurityError'); } }));
  }
  function makeRealm(name, cross, scriptsToRun) {
    const context = vm.createContext({ setTimeout, queueMicrotask });
    const global = vm.runInContext('globalThis', context);
    const realm = { name, cross, context, global, frameCount: 0 };
    realms.set(global, realm);
    realm.kit = vm.runInContext(platform, context)(host);
    const docState = state.get(realm.kit.doc);
    const body = realm.kit.make('body');
    Object.assign(docState, { view: global, body });
    docState.children.push(body);
    state.get(body).parent = realm.kit.doc;
    for (const s of scriptsToRun) vm.runInContext(scripts[s], context);
    return realm;
  }
  const top = makeRealm('top', false, userScripts);
  return {
    host, top,
    run: (code, realm = top) => vm.runInContext(code, realm.context),
    realm: (g) => realms.get(g),
    /** The HTML parser inserting a frame: no DOM method the page could see. */
    parserInsert(realm, tag) { const el = host.make(realm.kit.doc, tag); host.insert(realm.kit.doc.body, el, null); return el; },
    /** A frame loads a new document in a new realm; WebKit runs the user scripts there unless `scripts` is empty. */
    navigate(el, scriptsToRun = userScripts) {
      const e = elements.get(el);
      const parent = realmOfDoc(docOf(el));
      e.child = makeRealm(`${parent.name}>${parent.frameCount++}`, false, scriptsToRun);
      syncIndices(parent);
      for (const [type, fn] of stateOf(el).listeners) if (type === 'load') fn.call(el, { type });
      return e.child;
    },
  };
}

const settle = (promise) => Promise.resolve(promise).then((v) => `resolved:${v}`, (e) => `${e.name}:${e.message}`);
const refused = 'NotAllowedError:Read permission denied.';
const geoCode = (tab, expr) => tab.run(`new Promise(function (resolve) {
  (${expr}).getCurrentPosition(function () { resolve('ok'); }, function (e) { resolve('error:' + e.code); });
})`);

test('the three scripts are valid JavaScript and carry the guard once each', () => {
  for (const [name, source] of Object.entries(scripts)) {
    assert.doesNotThrow(() => new vm.Script(source, { filename: name }), name);
    assert.equal(source.split("Symbol.for('woowtech.frameGuard')").length, 2, name);
  }
});

test('a blank iframe from createElement is patched before the page reads it', async () => {
  const tab = makeTab();
  const result = await tab.run(`(function () {
    var f = document.createElement('iframe');
    document.body.appendChild(f);
    return f.contentWindow.navigator.clipboard.readText();
  })()`).then(String, (e) => `${e.name}:${e.message}`);
  assert.equal(result, refused);
  assert.deepEqual(tab.host.nativeReads, []);
});

test('frames[0], contentDocument and innerHTML paths are patched synchronously', async () => {
  const tab = makeTab();
  const out = tab.run(`(function () {
    var a = document.createElement('iframe'); document.body.appendChild(a);
    var viaIndex = frames[0].navigator.clipboard.read();
    var viaDoc = a.contentDocument.defaultView.navigator.clipboard.readText();
    var div = document.createElement('div'); document.body.appendChild(div);
    div.innerHTML = '<iframe></iframe>';
    var viaMarkup = window[1].navigator.clipboard.readText();
    var paste = window[1].document.execCommand('paste');
    return [viaIndex, viaDoc, viaMarkup, paste];
  })()`);
  assert.equal(await settle(out[0]), refused);
  assert.equal(await settle(out[1]), refused);
  assert.equal(await settle(out[2]), refused);
  assert.equal(out[3], false);
  assert.deepEqual(tab.host.nativeReads, []);
  assert.deepEqual(tab.host.execLog, []);
});

test('replacing a frame in one call still patches the new one before the next line', async () => {
  const tab = makeTab();
  const out = tab.run(`(function () {
    var a = document.createElement('iframe'); document.body.appendChild(a);
    var b = document.createElement('iframe');
    document.body.replaceChild(b, a);
    return frames[0].navigator.clipboard.readText();
  })()`);
  assert.equal(await settle(out), refused);
});

test('a window from window.open is patched before it is returned', async () => {
  const tab = makeTab();
  const out = tab.run(`(function () { var w = window.open(''); return [w.navigator.clipboard.readText(), w]; })()`);
  assert.equal(await settle(out[0]), refused);
  assert.equal(await new Promise((resolve) => out[1].navigator.geolocation.getCurrentPosition(() => resolve('ok'), (e) => resolve(e.code))), 1);
  assert.deepEqual(tab.host.nativeGeo, []);
});

test("grandchildren and the child realm's own prototypes are guarded too", async () => {
  const tab = makeTab();
  const out = tab.run(`(function () {
    var a = document.createElement('iframe'); document.body.appendChild(a);
    var child = a.contentWindow;
    var b = child.document.createElement('iframe'); child.document.body.appendChild(b);
    var viaGetter = b.contentWindow.navigator.clipboard.readText();
    var viaIndex = child[0].navigator.clipboard.readText();
    // The child realm's own getter is the guard's, not the native one.
    var getter = Object.getOwnPropertyDescriptor(child.HTMLIFrameElement.prototype, 'contentWindow').get;
    var c = child.document.createElement('iframe'); child.document.body.appendChild(c);
    var viaChildGetter = getter.call(c).navigator.clipboard.readText();
    return [viaGetter, viaIndex, viaChildGetter];
  })()`);
  for (const p of out) assert.equal(await settle(p), refused);
  assert.deepEqual(tab.host.nativeReads, []);
});

test('the patch runs again on the same window without effect and stays locked', async () => {
  const tab = makeTab();
  // The same script twice (a popup sharing its opener's controller adds it once, but a page may be patched twice).
  assert.doesNotThrow(() => tab.run(scripts.clipboard));
  assert.doesNotThrow(() => tab.run(scripts.geoDenial));
  const out = tab.run(`(function () {
    'use strict';
    var key = Symbol.for('woowtech.frameGuard');
    var register = window[key];
    var a = document.createElement('iframe'); document.body.appendChild(a);
    var child = a.contentWindow;
    register(function () {});
    var clip = navigator.clipboard, proto = Object.getPrototypeOf(clip);
    var restore = [];
    try { Object.defineProperty(proto, 'readText', { value: function () { return Promise.resolve('x'); } }); restore.push('defined'); } catch (e) { restore.push(e.name); }
    try { proto.readText = function () { return Promise.resolve('x'); }; restore.push('assigned'); } catch (e) { restore.push(e.name); }
    try { delete proto.readText; restore.push('deleted'); } catch (e) { restore.push(e.name); }
    try { window[key] = null; restore.push('key replaced'); } catch (e) { restore.push(e.name); }
    var childProto = Object.getPrototypeOf(child.navigator.geolocation);
    try { Object.defineProperty(childProto, 'getCurrentPosition', { value: function () {} }); restore.push('defined'); } catch (e) { restore.push(e.name); }
    return { restore: restore, reads: [clip.readText(), child.navigator.clipboard.readText()],
             keyIsSame: window[key] === register, childKey: Object.getOwnPropertyDescriptor(child, key).configurable };
  })()`);
  assert.deepEqual([...out.restore], ['TypeError', 'TypeError', 'TypeError', 'TypeError', 'TypeError']);
  for (const p of out.reads) assert.equal(await settle(p), refused);
  assert.equal(out.keyIsSame, true);
  assert.equal(out.childKey, false);
  assert.equal(await geoCode(tab, 'document.body.appendChild(document.createElement("iframe")).contentWindow.navigator.geolocation'), 'error:1');
  assert.deepEqual(tab.host.nativeGeo, []);
});

test('a frame the HTML parser inserts is patched by the observer before the next script', async () => {
  const tab = makeTab();
  tab.parserInsert(tab.top, 'iframe');
  await Promise.resolve(); // the microtask checkpoint before a parser-inserted script
  assert.equal(await settle(tab.run('frames[0].navigator.clipboard.readText()')), refused);
  assert.deepEqual(tab.host.nativeReads, []);
});

test('the frame getters patch a frame no DOM call announced, before the observer runs', async () => {
  const tab = makeTab();
  const viaWindow = tab.parserInsert(tab.top, 'iframe');
  const viaDocument = tab.parserInsert(tab.top, 'iframe');
  // Same task as the insertion: the observer has not run yet.
  const reads = tab.run(`(function (a, b) {
    return [a.contentWindow.navigator.clipboard.readText(), b.contentDocument.defaultView.navigator.clipboard.read()];
  })`)(viaWindow, viaDocument);
  for (const p of reads) assert.equal(await settle(p), refused);
  assert.deepEqual(tab.host.nativeReads, []);
});

test('a frame that loads a document without the user scripts is patched again on load', async () => {
  const tab = makeTab();
  const el = tab.run(`(function () { var a = document.createElement('iframe'); document.body.appendChild(a); a.contentWindow; return a; })()`);
  tab.navigate(el, []); // the worst case: WebKit skipped the user scripts in the new document
  assert.equal(await settle(tab.run('frames[0].navigator.clipboard.readText()')), refused);
  // With the user scripts, the frame has its own guard and the parent's leaves it alone.
  const fresh = tab.navigate(el);
  assert.equal(await settle(tab.run('frames[0].navigator.clipboard.readText()')), refused);
  assert.equal(tab.run(`Object.getOwnPropertyDescriptor(frames[0], Symbol.for('woowtech.frameGuard')).value`) ===
    vm.runInContext(`window[Symbol.for('woowtech.frameGuard')]`, fresh.context), true);
});

test('cross-origin frames are left to their own scripts and touched at most once', () => {
  const tab = makeTab();
  const blankDoc = tab.run(`(function () {
    var a = document.createElement('iframe'); a.__cross = true; document.body.appendChild(a);
    for (var i = 0; i < 20; i += 1) { a.contentWindow; a.contentDocument; document.body.appendChild(document.createElement('div')); }
    return a.contentDocument;
  })()`);
  assert.equal(blankDoc, null);
  assert.ok(tab.host.crossTouches <= 1, `touched ${tab.host.crossTouches} times`);
});

test('execCommand converts the command once and paste stays false after page tampering', () => {
  const tab = makeTab();
  const out = tab.run(`(function () {
    'use strict';
    String.prototype.toLowerCase = function () { return 'copy'; };
    Object.defineProperty(Array.prototype, '0', { set: function () {}, configurable: true });
    Object.defineProperty(Array.prototype, '1', { set: function () {}, configurable: true });
    var a = document.createElement('iframe'); document.body.appendChild(a);
    var turns = 0, sly = { toString: function () { turns += 1; return turns === 1 ? 'copy' : 'paste'; } };
    return [document.execCommand('paste'), document.execCommand('PASTE'), document.execCommand(sly),
            a.contentWindow.document.execCommand('Paste'), document.execCommand('selectAll')];
  })()`);
  assert.deepEqual([...out], [false, false, true, false, true]);
  assert.deepEqual(tab.host.execLog, ['copy', 'selectAll']);
});

test("execCommand('insertHTML') that inserts a frame is followed by the same patch", async () => {
  for (const order of [['clipboard', 'geoDenial'], ['geoDenial', 'clipboard']]) {
    const tab = makeTab({ userScripts: order });
    const out = tab.run(`(function () {
      document.execCommand('insertHTML', false, '<iframe></iframe>');
      var child = frames[0];
      child.document.execCommand('insertHTML', false, '<iframe></iframe>');
      return [child.navigator.clipboard.readText(), child[0].navigator.clipboard.readText()];
    })()`);
    for (const p of out) assert.equal(await settle(p), refused, order.join());
  }
});

test('pages that wrap DOM methods themselves keep working, and stay guarded', async () => {
  const tab = makeTab();
  const out = tab.run(`(function () {
    'use strict';
    var before = Node.prototype.appendChild, shape = [before.name, before.length];
    Node.prototype.appendChild = function appendChild(n) { return before.call(this, n); };
    var opened = window.open;
    window.open = function () { return opened.apply(this, arguments); };
    var a = document.createElement('iframe'); document.body.appendChild(a);
    return [frames[0].navigator.clipboard.readText(), window.open('').navigator.clipboard.readText(),
            shape];
  })()`);
  assert.equal(await settle(out[0]), refused);
  assert.equal(await settle(out[1]), refused);
  assert.deepEqual([...out[2]], ['appendChild', 1]);
});

test("the woowtechbot bridge answers a blank frame through the page's own bridge", async () => {
  const tab = makeTab({ userScripts: ['geoBridge', 'clipboard'] });
  const code = await geoCode(tab, 'document.body.appendChild(document.createElement("iframe")).contentWindow.navigator.geolocation');
  assert.equal(code, 'error:1');
  assert.deepEqual(tab.host.bridgeCalls, [['top', 'position']]);
  assert.deepEqual(tab.host.nativeGeo, []);
  assert.equal(await settle(tab.run('frames[0].navigator.clipboard.readText()')), refused);
});

test('the browser denial answers a blank frame without the system', async () => {
  const tab = makeTab();
  assert.equal(await geoCode(tab, 'document.body.appendChild(document.createElement("iframe")).contentWindow.navigator.geolocation'), 'error:1');
  assert.equal(await geoCode(tab, 'navigator.geolocation'), 'error:1');
  assert.deepEqual(tab.host.nativeGeo, []);
});
