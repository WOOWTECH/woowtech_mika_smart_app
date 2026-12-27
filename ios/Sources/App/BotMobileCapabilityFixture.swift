#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import AssistantBrowser
import AVFoundation
import SwiftUI
import WebKit

/// Closed, local HTML in the product BotWebSession. This is not a TLS, login,
/// service pairing, server upload, or physical capture fixture.
@MainActor enum BotMobileCapabilityFixture {
    static let flag = "-UITestBotMobileCapabilities"
    static let payload = Data("WOOW_BOT_MOBILE_FILE_V1\n".utf8)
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
}

@MainActor final class BotMobileCapabilityModel: ObservableObject {
    let session: BotWebSession
    let seed: URL
    @Published private(set) var captureAudit = "CAPTURE_NATIVE_UNREAD"
    func readCaptureAudit() {
        func name(_ device: AVMediaType) -> String {
            switch AVCaptureDevice.authorizationStatus(for: device) {
            case .notDetermined: return "undetermined"
            case .authorized: return "authorized"
            case .denied: return "denied"
            case .restricted: return "restricted"
            @unknown default: return "unknown"
            }
        }
        func captureName(_ state: WKMediaCaptureState) -> String {
            switch state {
            case .none: return "none"
            case .active: return "active"
            case .muted: return "muted"
            @unknown default: return "unknown"
            }
        }
        // Read-only actual OS state: no injected permission response or request.
        captureAudit = "CAPTURE_NATIVE_camera=" + name(.video) + ";microphone=" + name(.audio)
            + ";cameraCapture=" + captureName(session.webView.cameraCaptureState)
            + ";microphoneCapture=" + captureName(session.webView.microphoneCaptureState)
            + ";events=" + session.mediaTraceForTesting.joined(separator: "|")
    }
    init(namespace: UUID) throws {
        var record = try BotServiceRecord(name: "Local mobile fixture", address: "https://mobile-fixture.example.invalid")
        record.webProfileSelected = true
        session = BotWebSession(service: record, dataStore: .nonPersistent(), isSelected: { _ in true })
        seed = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BotMobileFixture.txt")
        if FileManager.default.fileExists(atPath: seed.path) {
            guard try Data(contentsOf: seed) == BotMobileCapabilityFixture.payload else { throw FixtureError.seedCollision }
        } else {
            try BotMobileCapabilityFixture.payload.write(to: seed, options: [.withoutOverwriting, .completeFileProtection])
        }
        session.webView.loadHTMLString(Self.html, baseURL: URL(string: record.origin + "/local-fixture"))
    }
    private enum FixtureError: Error { case seedCollision }
    private static let html = #"""
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src blob: data:; media-src blob: data:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'">
    <title>Bot mobile local fixture</title><style>body{font:17px -apple-system;padding:12px}button,input,textarea{font:17px -apple-system;display:block;margin:12px 0;min-height:44px}textarea{width:90%;height:80px}p{overflow-wrap:anywhere}</style></head><body>
    <p id="ready">BOT_MOBILE_READY</p><p id="sentinel"></p><textarea aria-label="Website draft" id="draft"></textarea>
    <input type="file" accept=".txt,text/plain" aria-label="Choose fixture file" id="file">
    <p id="fileResult">FILE_NONE</p>
    <input type="file" accept="image/*" aria-label="Choose fixture photo" id="photo"><p id="photoResult">PHOTO_NONE</p>
    <button id="download">Download fixture bytes</button>
    <button id="play">Play generated audio</button><p id="audioResult">AUDIO_IDLE</p>
    <button id="location">Request location</button><p id="locationResult">LOCATION_IDLE</p>
    <button id="camera">Request camera</button><button id="microphone">Request microphone</button><p id="captureResult">CAPTURE_IDLE</p>
    <button id="copyFixture">Copy fixture text</button><button id="readFixture">Read fixture text</button><button id="pasteFixture">Paste fixture by command</button><p id="clipboardResult">CLIPBOARD_IDLE</p>
    <button id="shareFixture">Share fixture link</button><p id="shareResult">SHARE_IDLE</p>
    <video id="fixtureVideo" controls muted loop playsinline preload="metadata" style="width:160px;height:96px"></video>
    <button id="videoPrepare">Prepare fixture video</button><button id="videoFullscreen">Open fixture video fullscreen</button><p id="videoResult">VIDEO_LOADING</p>
    <button id="holdCamera">Hold fixture camera</button><button id="holdMicrophone">Hold fixture microphone</button>
    <button id="readHeldCapture">Read held capture tracks</button><p id="heldCaptureResult">HELD_CAPTURE_IDLE</p>
    <script>
    const payload='WOOW_BOT_MOBILE_FILE_V1\n';
    const captureEvents=[];let captureStart=0;
    const captureAudit=document.createElement('p');captureAudit.setAttribute('aria-label','Capture event trace');document.body.appendChild(captureAudit);
    const captureDetail=document.createElement('p');captureDetail.setAttribute('aria-label','Capture track result');document.body.appendChild(captureDetail);
    function traceCapture(event){if(captureStart){captureEvents.push(Math.round(performance.now()-captureStart)+':'+event);captureAudit.textContent='CAPTURE_TRACE_'+captureEvents.slice(-16).join('|');}}
    document.addEventListener('visibilitychange',()=>traceCapture(document.visibilityState));
    window.addEventListener('blur',()=>traceCapture('blur'));window.addEventListener('focus',()=>traceCapture('focus'));

    document.getElementById('sentinel').textContent='DOCUMENT_'+crypto.randomUUID();
    file.onchange=async()=>{const f=file.files[0];fileResult.textContent=!f?'FILE_NONE':(f.name==='BotMobileFixture.txt' && await f.text()===payload?'FILE_EXACT_BYTES':'FILE_MISMATCH');};
    photo.onchange=async()=>{const f=photo.files[0];if(!f){photoResult.textContent='PHOTO_NONE';return;}try{const img=new Image();img.src=URL.createObjectURL(f);await img.decode();const c=document.createElement('canvas');c.width=img.width;c.height=img.height;const ctx=c.getContext('2d');ctx.drawImage(img,0,0);const p=ctx.getImageData(0,0,1,1).data;photoResult.textContent=img.width===37&&img.height===19&&p[0]===170&&p[1]===34&&p[2]===204?'PHOTO_FIXTURE_PIXELS_MATCH':'PHOTO_WRONG_IMAGE';URL.revokeObjectURL(img.src);}catch(e){photoResult.textContent='PHOTO_ERROR_'+e.name;}};
    download.onclick=()=>{const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([payload],{type:'text/plain'}));a.download='BotMobileDownload.txt';document.body.appendChild(a);a.click();a.remove();};
    let audio;
    play.onclick=async()=>{const b=new ArrayBuffer(44+16000),v=new DataView(b);function s(o,t){for(let i=0;i<t.length;i++)v.setUint8(o+i,t.charCodeAt(i));}s(0,'RIFF');v.setUint32(4,36+16000,true);s(8,'WAVE');s(12,'fmt ');v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);v.setUint32(24,8000,true);v.setUint32(28,16000,true);v.setUint16(32,2,true);v.setUint16(34,16,true);s(36,'data');v.setUint32(40,16000,true);audio=new Audio(URL.createObjectURL(new Blob([b],{type:'audio/wav'})));audio.onended=()=>audioResult.textContent='AUDIO_ENDED';try{await audio.play();audioResult.textContent='AUDIO_PLAYING';}catch(e){audioResult.textContent='AUDIO_ERROR_'+e.name;}};
    document.getElementById('location').onclick=()=>{locationResult.textContent='LOCATION_PENDING';navigator.geolocation.getCurrentPosition(p=>locationResult.textContent=p.coords.accuracy>=1000?'LOCATION_APPROXIMATE':Math.abs(p.coords.latitude-12.345)<0.0001&&Math.abs(p.coords.longitude+98.765)<0.0001?'LOCATION_FIXTURE_MATCH':'LOCATION_COORDINATES',e=>locationResult.textContent='LOCATION_ERROR_'+e.code,{timeout:30000,maximumAge:0});};
    async function capture(kind){captureStart=performance.now();captureEvents.length=0;traceCapture('request_'+kind);captureResult.textContent='CAPTURE_PENDING';captureDetail.textContent='';try{const stream=await navigator.mediaDevices.getUserMedia(kind==='camera'?{video:true}:{audio:true});const tracks=stream.getTracks(),expected=kind==='camera'?'video':'audio';const valid=tracks.length>0&&tracks.every(t=>t.kind===expected&&t.readyState==='live');tracks.forEach(t=>t.stop());captureDetail.textContent=valid&&tracks.every(t=>t.readyState==='ended')?'CAPTURE_TRACKS_'+expected+'_LIVE_THEN_ENDED':'CAPTURE_TRACKS_INVALID';captureResult.textContent='CAPTURE_ACQUIRED_AND_STOP_REQUESTED';}catch(e){traceCapture('reject_'+e.name);captureResult.textContent='CAPTURE_ERROR_'+e.name;}}
    camera.onclick=()=>capture('camera');microphone.onclick=()=>capture('microphone');
    // Unlike capture(), this retains the actual stream without stopping it in
    // JavaScript. A system transition must end every track; readback is passive.
    let heldCapture=null,heldKind='';
    function readHeldCapture(){const tracks=heldCapture?.getTracks()??[];heldCaptureResult.textContent=tracks.length>0&&tracks.every(t=>t.kind===heldKind)?'HELD_'+heldKind+'_'+(tracks.every(t=>t.readyState==='live')?'LIVE':tracks.every(t=>t.readyState==='ended')?'ENDED':'MIXED'):'HELD_INVALID';}
    async function holdCapture(kind){if(heldCapture){heldCaptureResult.textContent='HELD_DUPLICATE';return;}heldKind=kind==='camera'?'video':'audio';heldCaptureResult.textContent='HELD_PENDING';try{heldCapture=await navigator.mediaDevices.getUserMedia(kind==='camera'?{video:true}:{audio:true});heldCapture.getTracks().forEach(t=>t.addEventListener('ended',readHeldCapture));readHeldCapture();}catch(e){heldCaptureResult.textContent='HELD_ERROR_'+e.name;}}
    holdCamera.onclick=()=>holdCapture('camera');holdMicrophone.onclick=()=>holdCapture('microphone');
    document.getElementById('readHeldCapture').onclick=readHeldCapture;
    copyFixture.onclick=async()=>{try{await navigator.clipboard.writeText('WOOW_LOCAL_CLIPBOARD_V1');clipboardResult.textContent='CLIPBOARD_WRITTEN';}catch(e){clipboardResult.textContent='CLIPBOARD_ERROR_'+e.name;}};
    readFixture.onclick=async()=>{try{clipboardResult.textContent=await navigator.clipboard.readText()==='WOOW_LOCAL_CLIPBOARD_V1'?'CLIPBOARD_EXACT_MATCH':'CLIPBOARD_MISMATCH';}catch(e){clipboardResult.textContent='CLIPBOARD_ERROR_'+e.name;}};
    pasteFixture.onclick=()=>{let pasted=0;const sink=document.createElement('textarea');document.body.appendChild(sink);sink.addEventListener('paste',()=>pasted++);sink.focus();let r;try{r=document.execCommand('paste');}catch(e){r='error';}sink.remove();clipboardResult.textContent='CLIPBOARD_COMMAND_'+String(r).toUpperCase()+'_'+pasted;};
    shareFixture.onclick=async()=>{shareResult.textContent='SHARE_PENDING';try{await navigator.share({title:'Local simulator fixture',text:'WOOW_LOCAL_SHARE_V1',url:'https://mobile-fixture.example.invalid/shared-fixture'});shareResult.textContent='SHARE_COMPLETED';}catch(e){shareResult.textContent='SHARE_ERROR_'+e.name;}};
    fixtureVideo.onloadedmetadata=()=>videoResult.textContent='VIDEO_READY';
    fixtureVideo.addEventListener('webkitbeginfullscreen',()=>videoResult.textContent='VIDEO_FULLSCREEN_BEGAN');
    fixtureVideo.addEventListener('webkitendfullscreen',()=>{fixtureVideo.pause();videoResult.textContent='VIDEO_FULLSCREEN_ENDED';});
    fixtureVideo.onerror=()=>videoResult.textContent='VIDEO_LOAD_ERROR';
    fixtureVideo.src='data:video/mp4;base64,AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAQhbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAB9AAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAA0x0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAB9AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAKAAAABgAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAfQAAAIAAABAAAAAALEbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAoAAAAUABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAACb21pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAi9zdGJsAAAAv3N0c2QAAAAAAAAAAQAAAK9hdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAKAAYABIAAAASAAAAAAAAAABFExhdmM2My4xLjEwMiBsaWJ4MjY0AAAAAAAAAAAAAAAAGP//AAAANWF2Y0MBZAAK/+EAGGdkAAqs2UKNsBEAAAMAAQAAAwAUDxIllgEABmjr48siwP34+AAAAAAQcGFzcAAAAAEAAAABAAAAFGJ0cnQAAAAAAAAQQAAAAAAAAAAYc3R0cwAAAAAAAAABAAAAFAAABAAAAAAUc3RzcwAAAAAAAAABAAAAAQAAAKhjdHRzAAAAAAAAABMAAAABAAAIAAAAAAEAABQAAAAAAQAACAAAAAABAAAAAAAAAAEAAAQAAAAAAQAAFAAAAAABAAAIAAAAAAEAAAAAAAAAAQAABAAAAAABAAAUAAAAAAEAAAgAAAAAAQAAAAAAAAABAAAEAAAAAAEAABQAAAAAAQAACAAAAAABAAAAAAAAAAEAAAQAAAAAAQAAEAAAAAACAAAEAAAAABxzdHNjAAAAAAAAAAEAAAABAAAAFAAAAAEAAABkc3RzegAAAAAAAAAAAAAAFAAAAusAAAAQAAAADQAAAA0AAAANAAAAFgAAAA8AAAANAAAADQAAABYAAAAPAAAADQAAAA0AAAAWAAAADwAAAA0AAAANAAAAFQAAAA8AAAANAAAAFHN0Y28AAAAAAAAAAQAABFEAAABhdWR0YQAAAFltZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAACxpbHN0AAAAJKl0b28AAAAcZGF0YQAAAAEAAAAATGF2ZjYzLjEuMTAyAAAACGZyZWUAAAQYbWRhdAAAAq4GBf//qtxF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAxNjUgcjMyMjIgYjM1NjA1YSAtIEguMjY0L01QRUctNCBBVkMgY29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjUgLSBodHRwOi8vd3d3LnZpZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBjYWJhYz0xIHJlZj0zIGRlYmxvY2s9MTowOjAgYW5hbHlzZT0weDM6MHgxMTMgbWU9aGV4IHN1Ym1lPTcgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBtaXhlZF9yZWY9MSBtZV9yYW5nZT0xNiBjaHJvbWFfbWU9MSB0cmVsbGlzPTEgOHg4ZGN0PTEgY3FtPTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tpcD0xIGNocm9tYV9xcF9vZmZzZXQ9LTIgdGhyZWFkcz0zIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVhZHM9MCBucj0wIGRlY2ltYXRlPTEgaW50ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRyYT0wIGJmcmFtZXM9MyBiX3B5cmFtaWQ9MiBiX2FkYXB0PTEgYl9iaWFzPTAgZGlyZWN0PTEgd2VpZ2h0Yj0xIG9wZW5fZ29wPTAgd2VpZ2h0cD0yIGtleWludD0yNTAga2V5aW50X21pbj0xMCBzY2VuZWN1dD00MCBpbnRyYV9yZWZyZXNoPTAgcmNfbG9va2FoZWFkPTQwIHJjPWNyZiBtYnRyZWU9MSBjcmY9MjMuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAAgAAAADVliIQAEf/+5+P8Cmx5EcS+BZAGNqbXcqLo14dXGIU8gurtjqjfh3cMtTgUH12BEgAF7Br68QAAAAxBmiRsQR/+tSqAHjAAAAAJQZ5CeId/AGhBAAAACQGeYXRDfwCUgAAAAAkBnmNqQ38AlIEAAAASQZpoSahBaJlMCCP//rUqgB4xAAAAC0GehkURLDv/AGhBAAAACQGepXRDfwCUgQAAAAkBnqdqQ38AlIAAAAASQZqsSahBbJlMCCH//qpVADxgAAAAC0GeykUVLDv/AGhBAAAACQGe6XRDfwCUgAAAAAkBnutqQ38AlIAAAAASQZrwSahBbJlMCH///qmWAOaBAAAAC0GfDkUVLDv/AGhBAAAACQGfLXRDfwCUgQAAAAkBny9qQ38AlIAAAAARQZszSahBbJlMCG///qeEAccAAAALQZ9RRRUsN/8AlIEAAAAJAZ9yakN/AJSA';
    videoPrepare.onclick=async()=>{try{await fixtureVideo.play();fixtureVideo.pause();videoResult.textContent='VIDEO_PLAYED_AND_PAUSED';}catch(e){videoResult.textContent='VIDEO_PLAY_ERROR_'+e.name;}};
    videoFullscreen.onclick=()=>{try{fixtureVideo.play().catch(e=>videoResult.textContent='VIDEO_PLAY_ERROR_'+e.name);fixtureVideo.webkitEnterFullscreen();}catch(e){videoResult.textContent='VIDEO_FULLSCREEN_ERROR_'+e.name;}};
    </script></body></html>
    """#
}

@MainActor struct BotMobileCapabilityHarness: View {
    let namespace: UUID
    @State private var model: BotMobileCapabilityModel?
    @State private var failed = false
    var body: some View {
        Group {
            if let model { BotMobileCapabilitySurface(model: model, session: model.session) }
            else { Text(failed ? "FIXTURE_SETUP_FAILED" : "FIXTURE_LOADING") }
        }
        .task {
            guard model == nil else { return }
            do { model = try BotMobileCapabilityModel(namespace: namespace) }
            catch { failed = true }
        }
    }
}

@MainActor private struct BotMobileCapabilitySurface: View {
    @ObservedObject var model: BotMobileCapabilityModel
    @ObservedObject var session: BotWebSession
    @Environment(\.scenePhase) private var scene
    var body: some View {
        VStack(spacing: 0) {
            Button("Dismiss keyboard") { session.webView.endEditing(true) }.accessibilityIdentifier("mobile.keyboardDone")
            HStack {
                Button("Read system capture state") { model.readCaptureAudit() }
                    .accessibilityIdentifier("mobile.capture.readSystemState")
                Text(model.captureAudit).accessibilityIdentifier("mobile.capture.systemState")
            }
            BotMobileDownloadReceipt(downloads: session.downloads)
            BotWebSurface(session: session)
            if let consent = session.mediaConsent {
                Button("Allow website capture") { session.decideMediaConsent(consent.id, allow: true) }
                    .accessibilityIdentifier("mobile.capture.allow")
                Button("Deny website capture") { session.decideMediaConsent(consent.id, allow: false) }
                    .accessibilityIdentifier("mobile.capture.deny")
            }
            // G5: the App's own question before the system's (product dialog: bot.location.allow / .deny).
            if let consent = session.locationConsent {
                Button("Allow website location") { session.decideLocationConsent(consent.id, allow: true) }
                    .accessibilityIdentifier("mobile.location.allow")
                Button("Deny website location") { session.decideLocationConsent(consent.id, allow: false) }
                    .accessibilityIdentifier("mobile.location.deny")
            }
        }
        .onChange(of: scene, initial: true) { _, value in session.mediaSceneChanged(value) }
        .onAppear { session.enterMediaScreen() }
        .onDisappear { session.leaveMediaScreen() }
    }
}

@MainActor private struct BotMobileDownloadReceipt: View {
    @ObservedObject var downloads: BrowserDownloadManager
    var body: some View {
        Text(receipt).accessibilityIdentifier("mobile.download.receipt")
    }
    private var receipt: String {
        guard let item = downloads.items.last else { return "DOWNLOAD_NONE" }
        guard item.phase == .finished, let url = item.fileURL else { return "DOWNLOAD_INCOMPLETE" }
        return (try? Data(contentsOf: url)) == BotMobileCapabilityFixture.payload ? "DOWNLOAD_EXACT_BYTES" : "DOWNLOAD_MISMATCH"
    }
}
#endif
