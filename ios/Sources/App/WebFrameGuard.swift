import Foundation

/// Carries a page-world patch (WebClipboardScripts, WebGeolocationScripts) into the blank frames and windows a page
/// opens itself (G7, F5, G5).
///
/// The patches are WKUserScripts in every frame from document start, but WebKit does not run user scripts in a
/// frame's initial empty document: an `<iframe>` with no `src` (about:blank before any navigation), or the blank
/// window `window.open('')` returns. Those share the page's origin, so without this a page could reach the native
/// `navigator.clipboard` or `navigator.geolocation` through `frame.contentWindow`, `frames[0]` or the opened window,
/// and get WebKit's own Paste callout or location prompt instead of Play's answer. Here, in the page's own world:
/// - `patch(win)` runs on this frame now, and again on every same-origin child frame or opened window before the
///   page gets hold of it: in the `contentWindow` and `contentDocument` getters of `<iframe>`, `<frame>` and
///   `<object>`, right after `window.open`, and right after every DOM call that can insert a frame (appendChild,
///   innerHTML, document.write, execCommand('insertHTML') and the rest), so `frames[0]` on the next line is already
///   patched;
/// - the guard is installed into each adopted window too, so grandchildren and their own prototypes are covered;
/// - a frame created with `document.createElement` or found later is re-patched on every `load`, and a
///   MutationObserver catches frames the HTML parser inserts (it runs before the next parser-inserted script);
/// - a window is patched once: the first script to run installs the guard and leaves a locked
///   `Symbol.for('woowtech.frameGuard')` register on the window that the next script adds its patch to.
/// The patches lock what they replace (not writable, not configurable). The guard's own wrappers keep the native
/// attributes, so pages and polyfills that wrap DOM methods still can; a page cannot reach the native getters or
/// methods except from a frame the guard never saw. Cross-origin frames are left alone: `contentDocument` is null
/// for them and their own copy of the scripts runs in them.
///
/// Known gaps, not seen on a device: a frame navigated to `srcdoc`, `about:blank` or a same-origin URL gets a new
/// document, which relies on WebKit running the user scripts there (it does for every load but the initial empty
/// document); the `load` re-patch comes after such a document's own inline scripts. Frames inside a shadow root
/// inserted as part of a larger subtree are found through `window.length` only.
enum WebFrameGuard {
    /// `patch` is a page-world `function (win) { ... }`. It runs in the closure below, so it can use the captured
    /// natives (`apply`, `define`, `describe`, `protoOf`, `toStr`, `lower`) and `lock(target, name, value)`, and it
    /// must work for another window's realm (`win.DOMException`, `win.Promise`, `win.Document`).
    static func script(patch: String) -> String {
        """
        (function () {
          'use strict';
          var apply = Reflect.apply, define = Object.defineProperty, describe = Object.getOwnPropertyDescriptor,
              protoOf = Object.getPrototypeOf, empty = Object.create, hasOwn = Object.prototype.hasOwnProperty,
              toStr = String, lower = String.prototype.toLowerCase,
              Weak = WeakSet, weakHas = WeakSet.prototype.has, weakAdd = WeakSet.prototype.add;
          var KEY = Symbol.for('woowtech.frameGuard');
          function lock(target, name, value) {
            try { define(target, name, { value: value, writable: false, configurable: false }); } catch (e) {}
          }
          function getterOf(target, name) {
            for (var o = target; o; o = protoOf(o)) {
              var d = describe(o, name);
              if (d) return typeof d.get === 'function' ? d.get : null;
            }
            return null;
          }
          var patch = \(patch);
          var guard = null;
          try { if (apply(hasOwn, window, [KEY])) guard = window[KEY]; } catch (e) {}
          if (typeof guard !== 'function') guard = (function (root) {
            var patches = [], count = 0, watched = new Weak(), seen = new Weak();
            var addListener = EventTarget.prototype.addEventListener;
            var localName = getterOf(Element.prototype, 'localName');
            var listLength = getterOf(HTMLCollection.prototype, 'length');
            var tags = ['iframe', 'frame', 'object'], types = ['HTMLIFrameElement', 'HTMLFrameElement', 'HTMLObjectElement'];
            var byTag = empty(null);
            for (var t = 0; t < 3; t += 1) {
              var type = root[types[t]], proto = type && type.prototype;
              var getWin = getterOf(proto, 'contentWindow'), getDoc = getterOf(proto, 'contentDocument');
              if (getWin && getDoc) byTag[tags[t]] = { win: getWin, doc: getDoc };
            }
            var insertions = [['Node', 'appendChild'], ['Node', 'insertBefore'], ['Node', 'replaceChild'],
              ['Element', 'append'], ['Element', 'prepend'], ['Element', 'before'], ['Element', 'after'],
              ['Element', 'replaceWith'], ['Element', 'replaceChildren'], ['Element', 'insertAdjacentElement'],
              ['Element', 'insertAdjacentHTML'], ['Element', 'setHTMLUnsafe'], ['Element', 'moveBefore'],
              ['CharacterData', 'before'], ['CharacterData', 'after'], ['CharacterData', 'replaceWith'],
              ['DocumentFragment', 'append'], ['DocumentFragment', 'prepend'], ['DocumentFragment', 'replaceChildren'],
              ['ShadowRoot', 'setHTMLUnsafe'], ['Document', 'append'], ['Document', 'prepend'],
              ['Document', 'replaceChildren'], ['Document', 'write'], ['Document', 'writeln'], ['Document', 'execCommand'],
              ['Range', 'insertNode'], ['Range', 'surroundContents']];
            var markup = [['Element', 'innerHTML'], ['Element', 'outerHTML'], ['ShadowRoot', 'innerHTML']];
            function has(set, value) { return apply(weakHas, set, [value]); }
            function add(set, value) { apply(weakAdd, set, [value]); }
            function guarded(win) {
              try { return apply(hasOwn, win, [KEY]); } catch (e) { return true; }
            }
            function adopt(win) {
              if (win === null || win === undefined || guarded(win)) return;
              try { install(win); } catch (e) {}
            }
            function frameOf(el) {
              try { return byTag[apply(localName, el, [])] || null; } catch (e) { return null; }
            }
            function adoptFrame(el, pair) {
              try { if (apply(pair.doc, el, []) !== null) adopt(apply(pair.win, el, [])); } catch (e) {}
            }
            function watch(el, pair) {
              if (has(watched, el)) return;
              add(watched, el);
              try { apply(addListener, el, ['load', function () { adoptFrame(el, pair); }, true]); } catch (e) {}
            }
            function register(fn) {
              if (typeof fn !== 'function') return;
              define(patches, count, { value: fn });
              count += 1;
              try { fn(root); } catch (e) {}
            }
            function protoIn(win, type) {
              var ctor = win[type];
              return ctor && ctor.prototype;
            }
            function wrap(proto, name, after) {
              var d = proto && describe(proto, name);
              if (!d || typeof d.value !== 'function') return;
              var original = d.value;
              var wrapped = { [name]() {
                var result;
                try { result = apply(original, this, arguments); return result; } finally { after(result); }
              } }[name];
              try { define(wrapped, 'length', { value: original.length }); } catch (e) {}
              try { define(proto, name, { value: wrapped, writable: d.writable, enumerable: d.enumerable, configurable: d.configurable }); }
              catch (e) {}
            }
            function wrapSetter(proto, name, after) {
              var d = proto && describe(proto, name);
              if (!d || typeof d.set !== 'function') return;
              var set = d.set;
              try {
                define(proto, name, { get: d.get, enumerable: d.enumerable, configurable: d.configurable,
                                      set: function (value) { try { apply(set, this, [value]); } finally { after(); } } });
              } catch (e) {}
            }
            function wrapGetter(proto, name, pair) {
              var d = proto && describe(proto, name);
              if (!d || typeof d.get !== 'function') return;
              var get = d.get;
              try {
                define(proto, name, { set: d.set, enumerable: d.enumerable, configurable: d.configurable,
                                      get: function () {
                                        var value = apply(get, this, []);
                                        watch(this, pair);
                                        adoptFrame(this, pair);
                                        return value;
                                      } });
              } catch (e) {}
            }
            function hook(win) {
              var doc = win.document;
              var lists = [doc.getElementsByTagName('iframe'), doc.getElementsByTagName('frame'),
                           doc.getElementsByTagName('object')];
              var frameCount = getterOf(win, 'length');
              function rescan() {
                try {
                  for (var t = 0; t < 3; t += 1) {
                    var pair = byTag[tags[t]], list = lists[t];
                    if (!pair) continue;
                    var total = apply(listLength, list, []);
                    for (var i = 0; i < total; i += 1) {
                      var el = list[i];
                      if (el) { watch(el, pair); adoptFrame(el, pair); }
                    }
                  }
                  var frames = frameCount ? apply(frameCount, win, []) : 0;
                  for (var f = 0; f < frames; f += 1) {
                    var child = win[f];
                    if (child && !has(seen, child)) { add(seen, child); adopt(child); }
                  }
                } catch (e) {}
              }
              for (var t = 0; t < 3; t += 1) {
                var proto = protoIn(win, types[t]), pair = byTag[tags[t]];
                if (!pair) continue;
                wrapGetter(proto, 'contentWindow', pair);
                wrapGetter(proto, 'contentDocument', pair);
              }
              var created = function (el) { var pair = frameOf(el); if (pair) watch(el, pair); };
              wrap(protoIn(win, 'Document'), 'createElement', created);
              wrap(protoIn(win, 'Document'), 'createElementNS', created);
              for (var m = 0; m < insertions.length; m += 1) wrap(protoIn(win, insertions[m][0]), insertions[m][1], rescan);
              for (var s = 0; s < markup.length; s += 1) wrapSetter(protoIn(win, markup[s][0]), markup[s][1], rescan);
              var holder = win, opener = null;
              for (; holder && !(opener = describe(holder, 'open')); holder = protoOf(holder)) {}
              if (opener && typeof opener.value === 'function') {
                var open = opener.value;
                try {
                  define(holder, 'open', { writable: opener.writable, enumerable: opener.enumerable, configurable: opener.configurable,
                                        value: { open() { var opened = apply(open, this, arguments); adopt(opened); return opened; } }.open });
                } catch (e) {}
              }
              try {
                var observer = new win.MutationObserver(function () { rescan(); });
                observer.observe(doc, { childList: true, subtree: true });
              } catch (e) {}
              rescan();
            }
            function install(win) {
              define(win, KEY, { value: register });
              hook(win);
              for (var i = 0; i < count; i += 1) { try { patches[i](win); } catch (e) {} }
            }
            install(root);
            return register;
          })(window);
          guard(patch);
        })();
        """
    }
}
