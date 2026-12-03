#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import SwiftUI
import WebKit

/// Closed synthetic reading content in the product WK session/surface. No
/// service frontend, server reply, login, TLS or physical keyboard is exercised.
@MainActor enum BotWebReadingFixture {
    static let flag = "-UITestBotWebReading"
    static func requested(_ args: [String]) -> Bool { args.contains { $0.hasPrefix(flag) } }
    static func namespace(_ args: [String]) -> UUID? {
        let required = [flag, "-UITestMode", "-UITestNamespace"]
        guard required.allSatisfy({ wanted in args.filter { $0 == wanted }.count == 1 }),
              !args.contains(where: { $0.hasPrefix("-Live") }),
              !args.contains(where: { $0.hasPrefix("-UITest") && !required.contains($0) }),
              let index = args.firstIndex(of: "-UITestNamespace"), args.indices.contains(index + 1),
              let id = UUID(uuidString: args[index + 1]),
              id.uuidString.lowercased() == args[index + 1].lowercased() else { return nil }
        return id
    }

    static let html = #"""
    <!doctype html><html lang="en"><head>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'">
    <title>Local synthetic website reading</title>
    <style>
    *{box-sizing:border-box}html{-webkit-text-size-adjust:100%;scroll-behavior:auto;overflow-anchor:none}
    body{margin:0;padding:60px 12px 120px;font:16px -apple-system;background:white;color:#18202b}
    button,textarea{font:16px -apple-system}button{min-height:44px}
    #tools{position:fixed;z-index:2;top:0;left:0;right:0;height:56px;display:flex;gap:8px;padding:6px 12px;background:#edf1f5}
    article{height:96px;border-bottom:1px solid #aeb8c4;padding:12px 0}
    article p{margin:0;line-height:24px;white-space:nowrap}
    article.withCode{height:auto}pre{margin:12px 0;overflow-x:auto}
    .codeLine{display:block;height:22px;font:14px/22px ui-monospace,monospace;white-space:pre}
    #tail{display:block;width:100%;margin-top:12px}
    #editor{position:fixed;z-index:2;bottom:0;left:0;right:0;height:108px;padding:6px 12px;background:#edf1f5;display:flex;flex-direction:column;gap:4px}
    #draft{width:100%;height:48px;min-height:48px;resize:none}
    #latest{height:44px}
    </style></head><body>
    <nav id="tools" aria-label="Synthetic content controls">
    <button id="readCode" type="button">Read code middle</button>
    <button id="append" type="button">Append synthetic item</button>
    </nav>
    <main id="history" aria-label="Synthetic long website history"></main>
    <button id="tail" type="button">READING_LATEST_028</button>
    <section id="editor" aria-label="Local unsent editor">
    <textarea id="draft" aria-label="Website reading draft" autocorrect="off" autocapitalize="off" spellcheck="false"></textarea>
    <button id="latest" type="button">Return to latest</button>
    </section>
    <script>
    'use strict';
    const historyNode=document.getElementById('history'), draft=document.getElementById('draft');
    const tools=document.getElementById('tools'), editor=document.getElementById('editor');
    const tail=document.getElementById('tail'), latest=document.getElementById('latest');
    const documentIdentity=crypto.randomUUID();
    let count=0, tailTaps=0, hiddenEvents=0, visibleEvents=0;
    // Keep the first 32 events from each actual draft pointerdown so animation
    // scrolls cannot evict the focus boundary. Only this diagnostic buffer is
    // written; the snapshot reader and all layout/scroll observations are passive.
    const focusTrace=[];
    let focusTraceEpoch=0, focusTraceCount=0;
    function traceReadingEvent(kind){
      if(!focusTraceEpoch)return;
      const sequence=++focusTraceCount;
      if(focusTrace.length>=32)return;
      const rectOf=node=>{
        const rect=node.getBoundingClientRect();
        return {x:rect.x,y:rect.y,width:rect.width,height:rect.height};
      };
      let fixed=draft.parentElement;
      while(fixed&&getComputedStyle(fixed).position!=='fixed')fixed=fixed.parentElement;
      const viewport=window.visualViewport, active=document.activeElement;
      focusTrace.push({sequence,kind,ms:performance.now(),scrollY:window.scrollY,
        innerHeight:window.innerHeight,clientHeight:document.documentElement.clientHeight,
        viewport:viewport?{height:viewport.height,offsetTop:viewport.offsetTop,
          pageTop:viewport.pageTop,scale:viewport.scale}:null,
        activeElement:active?.id||active?.tagName||null,draftScrollTop:draft.scrollTop,
        draftRect:rectOf(draft),fixedAncestor:fixed?{id:fixed.id,rect:rectOf(fixed)}:null});
    }
    document.addEventListener('pointerdown',event=>{
      if(event.target!==draft)return;
      focusTrace.length=0;focusTraceCount=0;focusTraceEpoch++;
      traceReadingEvent('pointerdown');
    },{capture:true,passive:true});
    document.addEventListener('focusin',()=>traceReadingEvent('focusin'),{capture:true,passive:true});
    document.addEventListener('focusout',()=>traceReadingEvent('focusout'),{capture:true,passive:true});
    window.addEventListener('resize',()=>traceReadingEvent('window.resize'),{passive:true});
    window.addEventListener('scroll',()=>traceReadingEvent('window.scroll'),{passive:true});
    window.visualViewport?.addEventListener('resize',()=>traceReadingEvent('visualViewport.resize'),{passive:true});
    window.visualViewport?.addEventListener('scroll',()=>traceReadingEvent('visualViewport.scroll'),{passive:true});
    function addSyntheticItem(withCode=false){
      count++;
      const article=document.createElement('article');
      article.dataset.message=String(count);
      const label=document.createElement('p');
      label.textContent='SYNTHETIC_MESSAGE_'+String(count).padStart(3,'0');
      article.appendChild(label);
      const detail=document.createElement('p');detail.textContent='Local reading sample; never sent.';
      article.appendChild(detail);
      if(withCode){
        article.className='withCode';
        const pre=document.createElement('pre'), code=document.createElement('code');
        pre.setAttribute('aria-label','Synthetic 200 line code block');
        for(let line=1;line<=200;line++){
          const row=document.createElement('span');row.className='codeLine';row.id='code-'+line;
          row.textContent='CODE_'+String(line).padStart(3,'0')+' let sample = '+line+';';
          code.appendChild(row);
        }
        pre.appendChild(code);article.appendChild(pre);
      }
      historyNode.appendChild(article);
      tail.textContent='READING_LATEST_'+String(count).padStart(3,'0');
    }
    for(let message=1;message<=28;message++)addSyntheticItem(message===14);
    // Only explicit page actions scroll. No focus, resize, orientation or
    // lifecycle handler repairs reading position on behalf of the product.
    document.getElementById('readCode').onclick=()=>{
      const row=document.getElementById('code-100');
      window.scrollTo(0,window.scrollY+row.getBoundingClientRect().top-tools.getBoundingClientRect().bottom-8);
    };
    document.getElementById('append').onclick=()=>addSyntheticItem();
    latest.onpointerdown=event=>event.preventDefault(); // Preserve an already focused draft on this explicit action.
    latest.onclick=()=>window.scrollTo(0,document.documentElement.scrollHeight);
    tail.onclick=()=>tailTaps++;
    document.addEventListener('visibilitychange',()=>{
      if(document.hidden)hiddenEvents++;else visibleEvents++;
    });
    window.readingSnapshot=()=>{
      // Passive focus/typing diagnostics: document scroll versus visual viewport
      // movement and the textarea's own caret/scroll. No focus or offset writes.
      const viewport=window.visualViewport, draftRect=draft.getBoundingClientRect();
      const first=Array.from(document.querySelectorAll('.codeLine')).find(row=>{
        const rect=row.getBoundingClientRect();
        return rect.top>=tools.getBoundingClientRect().bottom && rect.bottom<=editor.getBoundingClientRect().top;
      });
      return {documentIdentity,origin:location.origin,messages:historyNode.children.length,
        codeLines:document.querySelectorAll('.codeLine').length,draft:draft.value,
        focused:document.activeElement===draft,scrollY:window.scrollY,
        innerHeight:window.innerHeight,clientHeight:document.documentElement.clientHeight,
        visualViewportHeight:viewport?.height??null,visualViewportOffsetTop:viewport?.offsetTop??null,
        visualViewportPageTop:viewport?.pageTop??null,visualViewportScale:viewport?.scale??null,
        draftTop:draftRect.top,draftBottom:draftRect.bottom,draftScrollTop:draft.scrollTop,
        selectionStart:draft.selectionStart,selectionEnd:draft.selectionEnd,
        firstCodeLine:first?Number(first.id.slice(5)):0,tailTaps,hiddenEvents,visibleEvents,
        focusTrace:{epoch:focusTraceEpoch,total:focusTraceCount,
          omitted:focusTraceCount-focusTrace.length,events:focusTrace}};
    };
    </script></body></html>
    """#
}

@MainActor private final class BotWebReadingModel: ObservableObject {
    let session: BotWebSession
    @Published private(set) var snapshot = "READING_UNREAD"
    private var sequence = 0

    init(namespace: UUID) throws {
        var record = try BotServiceRecord(name: "Local reading fixture",
            address: "https://reading-" + namespace.uuidString.lowercased() + ".example.invalid")
        record.webProfileSelected = true
        session = BotWebSession(service: record, dataStore: .nonPersistent(), isSelected: { _ in true })
        session.webView.loadHTMLString(BotWebReadingFixture.html, baseURL: URL(string: record.origin + "/local-reading"))
    }

    /// Explicit closed-page user action: end DOM editing as well as dismissing
    /// the native keyboard. UIView.endEditing alone can preserve DOM focus on
    /// iPad (CI 47061599927); it is not a positive control for blur/refocus.
    func dismissKeyboardAndBlurDraft() async {
        do {
            let blurred = try await session.webView.callAsyncJavaScript("""
            if (window !== window.top || location.origin !== expectedOrigin)
                throw new Error('Unexpected reading document');
            const draft = document.getElementById('draft');
            if (!(draft instanceof HTMLTextAreaElement))
                throw new Error('Missing reading draft');
            if (document.activeElement === draft)
                Reflect.apply(HTMLElement.prototype.blur, draft, []);
            return document.activeElement !== draft;
            """, arguments: ["expectedOrigin": session.service.origin], in: nil, contentWorld: .defaultClient)
            guard blurred as? Bool == true else { snapshot = "READING_DISMISS_FAILED"; return }
            session.webView.endEditing(true)
        } catch { snapshot = "READING_DISMISS_FAILED" }
    }

    /// Read-only evidence from the actual UIScrollView and document. Never
    /// focuses, scrolls, restores offsets or changes the native delegate.
    func readSnapshot() async {
        do {
            guard var result = try await session.webView.evaluateJavaScript("window.readingSnapshot()") as? [String: Any] else {
                snapshot = "READING_INVALID_SNAPSHOT"; return
            }
            let web = session.webView, scroll = web.scrollView
            sequence += 1
            result["sequence"] = sequence
            result["webIdentity"] = String(describing: ObjectIdentifier(web))
            result["persistent"] = web.configuration.websiteDataStore.isPersistent
            result["nativeOffsetY"] = Double(scroll.contentOffset.y)
            result["nativeContentHeight"] = Double(scroll.contentSize.height)
            result["nativeWidth"] = Double(web.bounds.width)
            result["nativeHeight"] = Double(web.bounds.height)
            result["nativeInsetTop"] = Double(scroll.contentInset.top)
            result["nativeInsetBottom"] = Double(scroll.contentInset.bottom)
            result["nativeAdjustedInsetTop"] = Double(scroll.adjustedContentInset.top)
            result["nativeAdjustedInsetBottom"] = Double(scroll.adjustedContentInset.bottom)
            result["nativeZoomScale"] = Double(scroll.zoomScale)
            result["isPad"] = web.traitCollection.userInterfaceIdiom == .pad
            result["attached"] = web.window != nil
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            snapshot = String(decoding: data, as: UTF8.self)
        } catch { snapshot = "READING_SNAPSHOT_FAILED" }
    }
}

@MainActor struct BotWebReadingHarness: View {
    let namespace: UUID
    @State private var model: BotWebReadingModel?
    @State private var failed = false
    var body: some View {
        Group {
            if let model { BotWebReadingSurface(model: model, session: model.session) }
            else { Text(failed ? "READING_FIXTURE_SETUP_FAILED" : "READING_FIXTURE_LOADING") }
        }
        .task {
            guard model == nil else { return }
            do { model = try BotWebReadingModel(namespace: namespace) }
            catch { failed = true }
        }
    }
}

@MainActor private struct BotWebReadingSurface: View {
    @ObservedObject var model: BotWebReadingModel
    @ObservedObject var session: BotWebSession
    @Environment(\.scenePhase) private var scene
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Dismiss keyboard") { Task { await model.dismissKeyboardAndBlurDraft() } }
                    .accessibilityIdentifier("reading.keyboardDone")
                Button("Read state") { Task { await model.readSnapshot() } }
                    .accessibilityIdentifier("reading.readState")
                Text("Snapshot").font(.caption2)
                    .accessibilityIdentifier("reading.snapshot").accessibilityValue(model.snapshot)
            }.frame(minHeight: 44)
            BotWebSurface(session: session)
        }
        .onChange(of: scene, initial: true) { _, value in session.mediaSceneChanged(value) }
        .onAppear { session.enterMediaScreen() }
        .onDisappear { session.leaveMediaScreen() }
    }
}
#endif
