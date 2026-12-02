#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import AssistantBrowser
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
    <script>
    const payload='WOOW_BOT_MOBILE_FILE_V1\n';
    document.getElementById('sentinel').textContent='DOCUMENT_'+crypto.randomUUID();
    file.onchange=async()=>{const f=file.files[0];fileResult.textContent=!f?'FILE_NONE':(f.name==='BotMobileFixture.txt' && await f.text()===payload?'FILE_EXACT_BYTES':'FILE_MISMATCH');};
    photo.onchange=()=>{photoResult.textContent=photo.files.length?'PHOTO_SELECTED':'PHOTO_NONE';};
    download.onclick=()=>{const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([payload],{type:'text/plain'}));a.download='BotMobileDownload.txt';document.body.appendChild(a);a.click();a.remove();};
    let audio;
    play.onclick=async()=>{const b=new ArrayBuffer(44+16000),v=new DataView(b);function s(o,t){for(let i=0;i<t.length;i++)v.setUint8(o+i,t.charCodeAt(i));}s(0,'RIFF');v.setUint32(4,36+16000,true);s(8,'WAVE');s(12,'fmt ');v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);v.setUint32(24,8000,true);v.setUint32(28,16000,true);v.setUint16(32,2,true);v.setUint16(34,16,true);s(36,'data');v.setUint32(40,16000,true);audio=new Audio(URL.createObjectURL(new Blob([b],{type:'audio/wav'})));audio.onended=()=>audioResult.textContent='AUDIO_ENDED';try{await audio.play();audioResult.textContent='AUDIO_PLAYING';}catch(e){audioResult.textContent='AUDIO_ERROR_'+e.name;}};
    document.getElementById('location').onclick=()=>{locationResult.textContent='LOCATION_PENDING';navigator.geolocation.getCurrentPosition(p=>locationResult.textContent=Math.abs(p.coords.latitude-12.345)<0.0001&&Math.abs(p.coords.longitude+98.765)<0.0001?'LOCATION_FIXTURE_MATCH':'LOCATION_COORDINATES',e=>locationResult.textContent='LOCATION_ERROR_'+e.code,{timeout:30000,maximumAge:0});};
    async function capture(kind){captureResult.textContent='CAPTURE_PENDING';try{const stream=await navigator.mediaDevices.getUserMedia(kind==='camera'?{video:true}:{audio:true});stream.getTracks().forEach(t=>t.stop());captureResult.textContent='CAPTURE_ACQUIRED_AND_STOP_REQUESTED';}catch(e){captureResult.textContent='CAPTURE_ERROR_'+e.name;}}
    camera.onclick=()=>capture('camera');microphone.onclick=()=>capture('microphone');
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
    let model: BotMobileCapabilityModel
    @ObservedObject var session: BotWebSession
    @Environment(\.scenePhase) private var scene
    var body: some View {
        VStack(spacing: 0) {
            Button("Dismiss keyboard") { session.webView.endEditing(true) }.accessibilityIdentifier("mobile.keyboardDone")
            BotMobileDownloadReceipt(downloads: session.downloads)
            BotWebSurface(session: session)
            if let consent = session.mediaConsent {
                Button("Deny website capture") { session.decideMediaConsent(consent.id, allow: false) }
                    .accessibilityIdentifier("mobile.capture.deny")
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
