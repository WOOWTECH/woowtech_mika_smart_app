#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import Foundation
import UIKit
import WebKit
import XCTest
import AssistantPersistence
@testable import WoowAssistant

/// Closed, nonpersistent real-WK DOM contracts. Positive policy cases explicitly
/// use MODEL admission predicates and programmatic focus; they do not prove a
/// trusted gesture, native IPC order, keyboard appearance or prevented reveal.
final class BotWebFixedEditorFocusCaptureTests: XCTestCase {
    @MainActor func testInstalledAdapterRejectsSyntheticAndUnpairedProgrammaticFocus() async throws {
        let origin = try BotServiceOrigin("https://capture-editor.invalid:8443")
        let supported = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)
        let script = try XCTUnwrap(BotWebFixedEditorFocusCapture.script(for: origin, systemVersion: supported))
        XCTAssertTrue(script.isForMainFrameOnly)
        XCTAssertEqual(script.injectionTime, .atDocumentStart)
        XCTAssertNotNil(BotWebFixedEditorFocusCapture.script(for: origin, systemVersion:
            OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 1)))
        for (major, minor) in [(17, 0), (18, 4), (26, 0), (26, 1), (26, 3), (27, 0)] {
            XCTAssertNil(BotWebFixedEditorFocusCapture.script(for: origin, systemVersion:
                OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)), "\(major).\(minor)")
        }
        let current = ProcessInfo.processInfo.operatingSystemVersion
        XCTAssertEqual(BotWebFixedEditorFocusCapture.script(for: origin) != nil,
                       current.majorVersion == 26 && current.minorVersion == 2)
        XCTAssertNil(BotWebFixedEditorFocusCapture.script(
            for: try BotServiceOrigin("http://192.168.1.2", allowHTTPLAN: true), systemVersion: supported))
        let host = try Host(install: true); defer { host.close() }; try await host.load()
        try await host.check("""
        const before=document.activeElement;
        const r=a.getBoundingClientRect();
        const down=()=>new PointerEvent('pointerdown',{bubbles:true,cancelable:true,pointerId:1,
            isPrimary:true,pointerType:'touch',button:0,clientX:r.x+10,clientY:r.y+10});
        const pointer=down(); ensure(!pointer.isTrusted,'no fabricated trusted gesture'); a.dispatchEvent(pointer);
        a.addEventListener('mousedown',e=>e.preventDefault(),{once:true});
        const mouse=new MouseEvent('mousedown',{bubbles:true,cancelable:true,button:0});
        ensure(!a.dispatchEvent(mouse) && mouse.defaultPrevented,'website cancellation preserved');
        ensure(document.activeElement===before,'cancelled dispatch cannot establish focus');
        a.dispatchEvent(down()); a.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,button:0}));
        ensure(globalThis.__captureCalls===0,'synthetic admission rejected');
        """)
        _ = try await host.js("""
        const a=document.getElementById('a');
        HTMLElement.prototype.focus.call(a,{preventScroll:true}); a.setSelectionRange(1,3);
        if(document.activeElement!==a || a.selectionStart!==1 || a.selectionEnd!==3) throw Error('page focus/selection');
        return true;
        """, world: .page)
        let calls = try await host.js("return globalThis.__captureCalls;")
        XCTAssertEqual(calls as? Int, 0, "Trusted programmatic focus without an admitted pointer must not refocus")
    }

    @MainActor func testPolicyRequiresExactOriginMainFrameAndVisibleFixedEditableTarget() async throws {
        let host = try Host(); defer { host.close() }; try await host.load()
        try await host.check("""
        const p=createPolicy(location.origin);
        ensure(p.eligible(a) && p.eligible(text),'visible fixed plain editors');
        for (const id of ['ordinary','password','email','disabled','readonly','offscreen'])
            ensure(!p.eligible(document.getElementById(id)),id);
        for (const origin of ['https://other.invalid','http://capture-editor.invalid','https://capture-editor.invalid:8443'])
            ensure(!createPolicy(origin).eligible(a),'origin mismatch: '+origin);
        for (const attr of ['hidden','inert']) {
            dock.setAttribute(attr,''); ensure(!p.eligible(a),attr); dock.removeAttribute(attr);
        }
        a.style.visibility='hidden'; ensure(!p.eligible(a),'hidden style'); a.style.visibility='';
        dock.style.height='12px'; dock.style.overflow='hidden';
        ensure(!p.eligible(a),'clipped'); dock.style.height=''; dock.style.overflow='';
        dock.style.transform='translateY(0px)'; ensure(!p.eligible(a),'transformed ancestor'); dock.style.transform='';
        const cover=document.createElement('div'); cover.style.cssText='position:fixed;inset:0;z-index:999';
        document.body.append(cover); ensure(!p.eligible(a),'occluded'); cover.remove();
        const child=document.createElement('iframe'); document.body.append(child);
        const childFactory=child.contentWindow.Function('return '+createPolicy.toString())();
        ensure(!childFactory(location.origin).allowed(),'inherited-origin subframe'); child.remove();
        const shadowHost=document.createElement('div'); document.body.append(shadowHost);
        const shadow=shadowHost.attachShadow({mode:'open'}), editor=document.createElement('textarea');
        shadow.append(editor); ensure(!p.eligible(editor),'shadow tree rejected'); shadowHost.remove();
        """)
    }

    @MainActor func testPolicyRejectsCancelledUnfinishedExpiredAndChangedGestureWithoutCreatingFocus() async throws {
        let host = try Host(); defer { host.close() }; try await host.load()
        try await host.check("""
        let now=0; const p=createPolicy(location.origin,()=>now), native=HTMLElement.prototype.focus;
        const arm=(pointer=()=>true,mouse=()=>true)=>{
            native.call(text,{preventScroll:true}); now=0;
            const r=a.getBoundingClientRect();
            ensure(p.begin(a,7,r.x+10,r.y+10,pointer),'model admission'); p.mouseDown(a,mouse);
        };
        arm(); ensure(!p.focus(a) && document.activeElement===text,'never establishes focus');
        arm(); native.call(a,{preventScroll:true}); ensure(p.focus(a),'positive same-active model');
        ensure(!p.focus(a),'consumed once');
        const r=a.getBoundingClientRect();
        ensure(!p.begin(a,7,r.x+10,r.y+10,()=>true),'already-active pointer rejected');
        // These booleans model real dispatch completion/cancellation, NOT isTrusted.
        for (const [pointerDone,mouseDone] of [[false,true],[true,false]]) {
            arm(()=>pointerDone,()=>mouseDone); native.call(a,{preventScroll:true});
            ensure(!p.focus(a),'cancelled or still-dispatching event');
        }
        arm(); native.call(a,{preventScroll:true}); now=751; ensure(!p.focus(a),'expired');
        arm(); native.call(a,{preventScroll:true}); now=-1; ensure(!p.focus(a),'invalid clock interval');
        native.call(text,{preventScroll:true}); now=0;
        p.begin(a,7,r.x+10,r.y+10,()=>true); native.call(a,{preventScroll:true});
        ensure(!p.focus(a),'missing mousedown');
        arm(); p.move(7,r.x+17,r.y+10); native.call(a,{preventScroll:true}); ensure(!p.focus(a),'dragged');
        arm(); p.move(8,r.x+10,r.y+10); native.call(a,{preventScroll:true}); ensure(!p.focus(a),'other pointer');
        arm(); p.cancel(); native.call(a,{preventScroll:true}); ensure(!p.focus(a),'cancel/hidden/page exit');
        arm(); p.blurred(a); native.call(a,{preventScroll:true}); ensure(!p.focus(a),'candidate blur');
        arm(); p.mouseDown(text,()=>true); native.call(a,{preventScroll:true}); ensure(!p.focus(a),'other mousedown');
        arm(); p.mouseDown(a,()=>true); native.call(a,{preventScroll:true}); ensure(!p.focus(a),'duplicate mousedown');
        arm(); native.call(a,{preventScroll:true}); a.readOnly=true;
        ensure(!p.focus(a),'became readonly'); a.readOnly=false;
        arm(); native.call(a,{preventScroll:true}); dock.style.position='static';
        ensure(!p.focus(a),'no longer fixed'); dock.style.position='';
        arm(); native.call(a,{preventScroll:true}); a.style.visibility='hidden';
        ensure(!p.focus(a),'became hidden'); a.style.visibility='';
        arm(); const tr=text.getBoundingClientRect(); native.call(a,{preventScroll:true});
        p.begin(text,8,tr.x+10,tr.y+10,()=>true); ensure(!p.focus(a),'replacement candidate');
        arm(); native.call(a,{preventScroll:true}); native.call(text,{preventScroll:true});
        ensure(!p.focus(a),'later redirect not reversed');
        arm(); await new Promise(resolve=>setTimeout(resolve,0));
        native.call(a,{preventScroll:true}); ensure(!p.focus(a),'next-task programmatic focus rejected');
        arm(); native.call(a,{preventScroll:true}); a.remove(); ensure(!p.focus(a),'disconnected');
        """)
    }

    @MainActor func testFocusCapturePreservesSelectionAndLaterWebsiteSelectionRedirectOrBlur() async throws {
        let host = try Host(); defer { host.close() }; try await host.load()
        _ = try await host.js("""
        const a=document.getElementById('a'), text=document.getElementById('text');
        const native=HTMLElement.prototype.focus;
        a.focus=()=>{throw Error('page own method used')};
        HTMLElement.prototype.focus=()=>{throw Error('page prototype method used')};
        window.events=[]; window.mode='selection';
        for(const name of ['focus','blur','focusin','focusout'])
            document.addEventListener(name,e=>window.events.push(name+':'+e.target.id),true);
        // Target-phase website focus runs AFTER the policy's document capture.
        a.addEventListener('focus',()=>{
            if(window.mode==='selection') a.setSelectionRange(2,5,'forward');
            if(window.mode==='redirect') native.call(text,{preventScroll:true});
            if(window.mode==='blur') a.blur();
        });
        return true;
        """, world: .page)
        for mode in ["selection", "redirect", "blur"] {
            var baseline: [String]?
            for admitted in [false, true] {
                _ = try await host.js("HTMLElement.prototype.focus.call(document.getElementById('text'),{preventScroll:true}); return true;")
                _ = try await host.js("window.mode='\(mode)'; window.events=[]; return true;", world: .page)
                try await host.check("""
                const native=HTMLElement.prototype.focus, p=createPolicy(location.origin);
                native.call(text,{preventScroll:true});
                a.value='abcdef'; a.setSelectionRange(1,4,'backward');
                let attempts=0, captureError=null;
                const capture=e=>{
                    if(e.target!==a)return;
                    try {
                        ensure(e.isTrusted && e.eventPhase===Event.CAPTURING_PHASE,'real WK focus capture, not forged event');
                        ensure(document.activeElement===a,'DOM focus already established');
                        const selection=[a.selectionStart,a.selectionEnd,a.selectionDirection].join(',');
                        const x=scrollX,y=scrollY;
                        if(p.focus(a))attempts++;
                        ensure(selection===[a.selectionStart,a.selectionEnd,a.selectionDirection].join(','),'same-element call preserved selection');
                        ensure(a.value==='abcdef' && scrollX===x && scrollY===y,'no value/scroll rewrite');
                    } catch(error) { captureError=String(error); }
                };
                document.addEventListener('focus',capture,true);
                if(\(admitted ? "true" : "false")) {
                    const r=a.getBoundingClientRect();
                    ensure(p.begin(a,1,r.x+10,r.y+10,()=>true),'MODEL pointer admission');
                    p.mouseDown(a,()=>true);
                }
                native.call(a,{preventScroll:true});
                document.removeEventListener('focus',capture,true);
                ensure(captureError===null,captureError);
                ensure(attempts===\(admitted ? 1 : 0),'exact model attempt count');
                ensure(!p.focus(a),'cannot undo later website action');
                \(mode == "selection" ? "ensure(document.activeElement===a && a.selectionStart===2 && a.selectionEnd===5,'website selection wins');" : mode == "redirect" ? "ensure(document.activeElement===text,'website redirect wins');" : "ensure(document.activeElement!==a,'website blur wins');")
                """)
                // Compare focus/blur sequence from programmatic WK focus
                // with/without model admission; no extra DOM events are allowed.
                let events = try await host.js("return window.events;", world: .page) as? [String]
                let recorded = try XCTUnwrap(events)
                if admitted {
                    XCTAssertEqual(recorded, try XCTUnwrap(baseline), mode)
                } else {
                    baseline = recorded
                    XCTAssertEqual(recorded.filter { $0 == "focus:a" }.count, 1, mode)
                }
            }
        }
    }

    @MainActor private final class Host: NSObject, WKNavigationDelegate {
        let web: WKWebView
        private let window: UIWindow
        private weak var previous: UIWindow?
        private var expected: WKNavigation?
        private var result: Result<Void, Error>?
        private static let origin = try! BotServiceOrigin("https://capture-editor.invalid")

        init(install: Bool = false) throws {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { throw Failure.noScene }
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            if install {
                // Passive call counter forwarding to real WebKit. It never
                // changes candidate admission or creates a trusted event.
                configuration.userContentController.addUserScript(WKUserScript(source: """
                globalThis.__captureCalls=0;
                (()=>{const original=HTMLElement.prototype.focus;
                    HTMLElement.prototype.focus=function(options){
                        globalThis.__captureCalls++;
                        return Reflect.apply(original,this,[options]);
                    };
                })();
                """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
                // Explicit version input tests the closed adapter on the host
                // runtime; it does NOT claim that runtime has 26.2 IPC behavior.
                configuration.userContentController.addUserScript(BotWebFixedEditorFocusCapture.script(
                    for: Self.origin, systemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0))!)
            }
            web = WKWebView(frame: scene.coordinateSpace.bounds, configuration: configuration)
            window = UIWindow(windowScene: scene)
            previous = scene.windows.first(where: \.isKeyWindow)
            super.init()
            let controller = UIViewController(); controller.view = web
            window.rootViewController = controller; window.makeKeyAndVisible()
            web.navigationDelegate = self
        }

        func load() async throws {
            expected = web.loadHTMLString(Self.html, baseURL: Self.origin.url)
            guard expected != nil else { throw Failure.noNavigation }
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while result == nil && ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            guard let result else { throw Failure.deadline }; try result.get()
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(navigation, .success(())) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(navigation, .failure(error)) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(navigation, .failure(error)) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { if result == nil { result = .failure(Failure.processTerminated) } }
        private func finish(_ navigation: WKNavigation?, _ value: Result<Void, Error>) {
            if navigation === expected && result == nil { result = value }
        }
        func js(_ body: String, world: WKContentWorld? = nil) async throws -> Any? {
            try await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: world ?? .defaultClient)
        }
        func check(_ body: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            let value = try await js("""
            const createPolicy=\(BotWebFixedEditorFocusCapture.policySource);
            const ensure=(value,message)=>{if(!value)throw Error(message)};
            const a=document.getElementById('a'), text=document.getElementById('text'), dock=document.getElementById('dock');
            \(body)
            return 'OK';
            """)
            XCTAssertEqual(value as? String, "OK", file: file, line: line)
        }
        func close() {
            web.stopLoading(); web.navigationDelegate = nil; web.removeFromSuperview()
            window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
        }
        private static let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline' 'unsafe-eval'; frame-src about:; connect-src 'none'">
        <style>body{margin:0} #dock{position:fixed;left:20px;top:80px;width:240px;padding:8px}
        textarea,input{display:block;box-sizing:border-box;width:200px;height:32px;margin:4px}
        #offscreen{position:absolute;left:-1000px} #ordinary{position:absolute;top:420px}</style>
        <div id="dock"><textarea id="a">abcdef</textarea><input id="text" type="text">
        <input id="password" type="password"><input id="email" type="email">
        <input id="disabled" disabled><textarea id="readonly" readonly></textarea><textarea id="offscreen"></textarea></div>
        <textarea id="ordinary"></textarea>
        """
    }
    private enum Failure: Error { case noScene, noNavigation, deadline, processTerminated }
}
#endif
