import Foundation
import WebKit
import AssistantPersistence

/// Version-sensitive experiment. Unlike the separate focusin candidate,
/// this runs during natural focus capture, after DOM focus has been established.
/// WebKit 26.2 / SDK >= 18.4 can send its refocus IPC before the original focus
/// notification (Element::dispatchFocusEvent / WebPage::elementDidRefocus).
/// That advances native input-session timing before later website focus handlers;
/// it is NOT a guarantee of unchanged keyboard behavior or a general reveal fix.
enum BotWebFixedEditorFocusCapture {
    /// Limit activation to the source-reviewed 26.2 train used for runtime
    /// validation. This is not a security gate or proof of a keyboard fix.
    /// Keep future/older trains disabled until their focus ordering is reviewed.
    @MainActor static func script(
        for origin: BotServiceOrigin,
        systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> WKUserScript? {
        guard systemVersion.majorVersion == 26, systemVersion.minorVersion == 2,
              !origin.insecureLAN, origin.url.scheme == "https",
              let data = try? JSONEncoder().encode(origin.value),
              let literal = String(data: data, encoding: .utf8) else { return nil }
        return WKUserScript(source: """
        (() => {
            'use strict';
            const policy = (\(policySource))(\(literal));
            if (!policy.contextAllowed()) return;
            const target = event => event.composedPath()[0];
            // In 26.2 EventDispatcher resets eventPhase before default handlers.
            // Focus called synchronously by pointer/mouse handlers is rejected.
            const finished = event => () => event.isTrusted &&
                event.eventPhase === Event.NONE && !event.defaultPrevented;
            const plain = event => event.button === 0 && !event.altKey &&
                !event.ctrlKey && !event.metaKey && !event.shiftKey;
            const listen = (name, body) => document.addEventListener(name, body, {capture:true, passive:true});
            listen('pointerdown', event => {
                policy.cancel();
                if (!event.isTrusted || !event.isPrimary || !plain(event) ||
                    !['mouse','touch','pen'].includes(event.pointerType)) return;
                policy.begin(target(event), event.pointerId, event.clientX, event.clientY, finished(event));
            });
            listen('mousedown', event => {
                if (!event.isTrusted || !plain(event)) { policy.cancel(); return; }
                policy.mouseDown(target(event), finished(event));
            });
            listen('pointermove', event => {
                const samples = typeof event.getCoalescedEvents === 'function' ? event.getCoalescedEvents() : [];
                for (const sample of [...samples, event])
                    policy.move(sample.pointerId, sample.clientX, sample.clientY);
            });
            listen('pointerup', event => policy.move(event.pointerId, event.clientX, event.clientY));
            for (const name of ['pointercancel','dragstart','visibilitychange','keydown','wheel'])
                listen(name, () => policy.cancel());
            listen('focus', event => {
                if (!event.isTrusted) { policy.cancel(); return; }
                policy.focus(target(event));
            });
            // Moving focus normally blurs the PREVIOUS element first.
            listen('blur', event => policy.blurred(target(event)));
            window.addEventListener('blur', () => policy.cancel(), {passive:true});
            window.addEventListener('pagehide', () => policy.cancel(), {passive:true});
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    /// Independent DOM policy for closed WK contracts. Model admission closures
    /// exercise policy only; the installed adapter never accepts test predicates.
    /// No returned object, bridge, message handler or native privilege is exposed
    /// to the page. A trusted focus event alone does NOT prove a user gesture.
    static let policySource = #"""
    (function(expectedOrigin, clock) {
        'use strict';
        clock = clock || (() => performance.now());
        const nativeFocus = HTMLElement.prototype.focus;
        let candidate = null, timer = null;
        const cancel = () => { candidate = null; clearTimeout(timer); timer = null; };
        const contextAllowed = () => window === window.top && location.protocol === 'https:' && location.origin === expectedOrigin;
        const allowed = () => contextAllowed() && document.visibilityState === 'visible';
        const inside = (r, left, top, right, bottom) =>
            r.left >= left && r.top >= top && r.right <= right && r.bottom <= bottom;
        function eligible(element) {
            if (!allowed() || !element || !element.isConnected || element.ownerDocument !== document ||
                element.getRootNode() !== document ||
                !(element instanceof HTMLTextAreaElement ||
                  (element instanceof HTMLInputElement && element.type === 'text')) ||
                element.disabled || element.readOnly || element.matches(':disabled') ||
                element.closest('[inert], [hidden], [aria-hidden="true"]')) return false;
            const rect = element.getBoundingClientRect(), viewport = window.visualViewport;
            const left = viewport ? viewport.offsetLeft : 0, top = viewport ? viewport.offsetTop : 0;
            const width = viewport ? viewport.width : document.documentElement.clientWidth;
            const height = viewport ? viewport.height : document.documentElement.clientHeight;
            if (element.getClientRects().length !== 1 || rect.width < 4 || rect.height < 4 ||
                !inside(rect, left, top, left + width, top + height)) return false;
            let fixed = false;
            for (let node = element; node; node = node.parentElement) {
                const style = getComputedStyle(node);
                if (style.display === 'none' || style.visibility !== 'visible' || Number(style.opacity) !== 1 ||
                    style.pointerEvents === 'none' || style.transform !== 'none' || style.perspective !== 'none' ||
                    style.filter !== 'none' || style.clipPath !== 'none' ||
                    (style.webkitMaskImage && style.webkitMaskImage !== 'none') ||
                    style.contain !== 'none' || style.willChange !== 'auto' ||
                    (style.contentVisibility && style.contentVisibility !== 'visible')) return false;
                if (node !== element && style.position === 'fixed') fixed = true;
                if (node !== element && (style.overflowX !== 'visible' || style.overflowY !== 'visible')) {
                    const box = node.getBoundingClientRect();
                    if (style.overflowX !== 'visible' &&
                        (rect.left < box.left + node.clientLeft || rect.right > box.left + node.clientLeft + node.clientWidth)) return false;
                    if (style.overflowY !== 'visible' &&
                        (rect.top < box.top + node.clientTop || rect.bottom > box.top + node.clientTop + node.clientHeight)) return false;
                }
            }
            if (!fixed) return false;
            // Conservative clipping/occlusion checks, not a pixel-perfect proof.
            return [[rect.left+1,rect.top+1], [rect.right-1,rect.top+1],
                    [rect.left+1,rect.bottom-1], [rect.right-1,rect.bottom-1],
                    [(rect.left+rect.right)/2,(rect.top+rect.bottom)/2]]
                .every(([x,y]) => document.elementFromPoint(x,y) === element);
        }
        function begin(element, pointerID, x, y, pointerFinished) {
            cancel();
            if (!eligible(element) || document.activeElement === element ||
                !Number.isFinite(x) || !Number.isFinite(y) || document.elementFromPoint(x,y) !== element) return false;
            candidate = {element, pointerID, x, y, at:clock(), pointerFinished, mouseFinished:null};
            timer = setTimeout(cancel, 750);
            return true;
        }
        function mouseDown(element, mouseFinished) {
            if (!candidate || candidate.element !== element || candidate.mouseFinished) { cancel(); return; }
            candidate.mouseFinished = mouseFinished;
            // Expire at the next timer opportunity instead of keeping a long
            // post-mousedown window. Cross-task-source ordering is NOT a proof
            // of natural focus; fail closed when expiration runs before focus.
            clearTimeout(timer);
            timer = setTimeout(cancel, 0);
        }
        function move(pointerID, x, y) {
            if (candidate && (candidate.pointerID !== pointerID || !Number.isFinite(x) || !Number.isFinite(y) ||
                Math.hypot(x-candidate.x, y-candidate.y) > 6)) cancel();
        }
        function focus(element) {
            const pending = candidate;
            cancel(); // Consume BEFORE native call; never repair a later redirect/blur.
            if (!pending || pending.element !== element || document.activeElement !== element ||
                clock()-pending.at < 0 || clock()-pending.at > 750 || !pending.mouseFinished ||
                !pending.pointerFinished() || !pending.mouseFinished() || !eligible(element)) return false;
            Reflect.apply(nativeFocus, element, [{preventScroll:true}]);
            return true;
        }
        return {contextAllowed, allowed, eligible, begin, mouseDown, move, focus, cancel,
            blurred: element => { if (candidate && candidate.element === element) cancel(); }};
    })
    """#
}
