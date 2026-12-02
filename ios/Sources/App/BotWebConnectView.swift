#if WOOWTECHBOT
import AssistantPersistence
import AVFoundation
import SwiftUI
import VisionKit

/// The choice is explicit even when a native service has the same origin.
struct BotWebProfileChoice: View {
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    let origin: String
    let open: (UUID, URL?) -> Void
    let close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var error = false
    init(workspace: BotWorkspaceStore, localizer: AppLocalizer, origin: String,
         open: @escaping (UUID, URL?) -> Void, close: (() -> Void)? = nil) {
        self.workspace = workspace; self.localizer = localizer; self.origin = origin; self.open = open; self.close = close
    }
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }
    private var profiles: [BotServiceRecord] {
        workspace.services.filter { $0.nativePairing != true && $0.nativeVerified != true && $0.origin == origin }
    }
    var body: some View {
        NavigationStack {
            List {
                Text(t("網站登入與原生連線分開。請選擇既有網站設定檔，或建立新的隔離設定檔；可能需要重新登入。",
                       "Website sign-in is separate from the native connection. Choose an existing website profile or create an isolated one; you may need to sign in again."))
                ForEach(profiles) { profile in
                    Button {
                        do {
                            try workspace.restoreWebProfile(profile.id)
                            if close == nil { dismiss() }
                            open(profile.id, nil)
                        } catch { error = true }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(profile.name)
                            Text(String(profile.profileID.uuidString.suffix(8)) + " · " +
                                 t("登入狀態由網站顯示", "Sign-in status is shown by the website"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("bot.webProfile.\(profile.id)")
                }
                Button(t("新增隔離網站設定檔", "New isolated website profile")) { adding = true }
                    .accessibilityIdentifier("bot.webProfile.new")
                if error { Text(t("無法開啟設定檔，請重試。", "Could not open the profile. Try again.")).foregroundStyle(.red) }
            }
            .navigationTitle(t("網站工作區", "Website workspace"))
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button(t("關閉", "Close")) { if let close { close() } else { dismiss() } }
                    .accessibilityIdentifier("bot.webProfile.close")
            } }
            .sheet(isPresented: $adding) {
                BotWebConnectView(workspace: workspace, localizer: localizer, fixedOrigin: origin) { id, url in
                    adding = false; if close == nil { dismiss() }; open(id, url)
                }
            }
        }
    }
}

/// Website authentication is performed only by the selected service's page.
struct BotWebConnectView: View {
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    var existing: BotServiceRecord? = nil
    var fixedOrigin: String? = nil
    var startWithCamera = false
    let open: (UUID, URL?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var link = ""
    @State private var pending: Pending?
    @State private var error: String?
    @State private var storageUncertain = false
    @State private var submitting = false
    @State private var scanning = false
    @State private var cameraStarting = false
    @State private var visible = false
    @State private var initialScannerRequested = false
    @FocusState private var focus: Field?
    private enum Field: Hashable { case address, code, link }
    private struct Pending { let origin: BotServiceOrigin; let url: URL? }
    init(workspace: BotWorkspaceStore, localizer: AppLocalizer, existing: BotServiceRecord? = nil,
         fixedOrigin: String? = nil, startWithCamera: Bool = false, open: @escaping (UUID, URL?) -> Void) {
        self.workspace = workspace; self.localizer = localizer; self.existing = existing
        self.fixedOrigin = fixedOrigin; self.startWithCamera = startWithCamera; self.open = open
    }
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(t("網站使用獨立登入；原生連線不代表網站已登入。", "The website has its own sign-in; a native connection does not sign you in to it."))
                    TextField(t("服務 HTTPS 網址", "Service HTTPS address"), text: $address)
                        .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .address).disabled(fixedOrigin != nil || existing != nil)
                        .accessibilityIdentifier("bot.webPair.address")
                    Text(t("配對碼", "Pairing code")).font(.headline)
                    SecureField(t("配對連結", "Pairing link"), text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focus, equals: .link)
                        .accessibilityIdentifier("bot.webPair.link")
                    HStack {
                        PasteButton(payloadType: String.self) { values in if let value = values.first { prepareLink(value) } }
                            .accessibilityIdentifier("bot.webPair.paste")
                        Button(t("使用連結", "Use link")) { let value = link; link = ""; prepareLink(value) }
                            .disabled(link.isEmpty || submitting || storageUncertain).accessibilityIdentifier("bot.webPair.useLink")
                    }
                    SecureField(t("配對碼", "Pairing code"), text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focus, equals: .code)
                        .accessibilityIdentifier("bot.webPair.code")
                    Button(t("使用配對碼", "Use pairing code")) { prepareCode() }
                        .disabled(address.isEmpty || code.isEmpty || submitting || storageUncertain)
                        .accessibilityIdentifier("bot.webPair.useCode")
                    if scanning {
                        BotQRScanner { raw in scanning = false; if let raw { prepareLink(raw) } }
                            .frame(height: 210).accessibilityIdentifier("bot.webPair.camera")
                    } else {
                        Button(t("掃描 QR 碼", "Scan QR code")) { Task { await startScanner() } }
                            .disabled(submitting || storageUncertain).accessibilityIdentifier("bot.webPair.scan")
                    }
                    Divider()
                    Text(t("電子信箱登入", "Email sign-in")).font(.headline)
                    Text(t("開啟服務網站後，若服務提供電子信箱登入，請在網站輸入信箱及驗證資料。並非所有服務都提供此選項。",
                           "After opening the service website, enter your email and verification details there if it offers email sign-in. Not all services offer it."))
                    Button(t("前往網站登入", "Open website sign-in")) { prepareEmail() }
                        .disabled(address.isEmpty || submitting || storageUncertain).accessibilityIdentifier("bot.webPair.email")
                    if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("bot.webPair.error") }
                }.frame(maxWidth: 600, alignment: .leading).padding()
            }
            .navigationTitle(t("網站登入", "Website sign-in"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(t("關閉", "Close")) { clear(); dismiss() }.accessibilityIdentifier("bot.webPair.close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(t("完成", "Done")) { focus = nil }.accessibilityIdentifier("bot.webPair.keyboardDone")
                }
            }
            .task {
                guard startWithCamera, !initialScannerRequested else { return }
                initialScannerRequested = true
                await startScanner()
            }
            .onAppear { visible = true; address = existing?.origin ?? fixedOrigin ?? "" }
            .onDisappear { visible = false; scanning = false; clear() }
            .alert(t("開啟此服務網站？", "Open this service website?"), isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                Button(t("取消", "Cancel"), role: .cancel) { clear() }
                Button(t("開啟網站", "Open website")) { confirm() }
            } message: {
                Text((pending?.origin.value ?? "") + "\n" + t("網站會自行處理登入，可能需要重新配對。", "The website handles its own sign-in and may require pairing again."))
            }
        }
    }
    private func clear() { link = ""; code = ""; pending = nil }
    private func accept(_ candidate: Pending) throws {
        if let fixed = existing?.origin ?? fixedOrigin, try BotServiceOrigin(fixed).value != candidate.origin.value {
            throw BotServiceError.invalidAddress
        }
        address = candidate.origin.value; pending = candidate; scanning = false; error = nil; focus = nil
    }
    private func prepareLink(_ raw: String) {
        guard !submitting, !storageUncertain else { return }
        link = ""; code = ""
        do { let result = try BotPairingLink.invitation(raw); try accept(Pending(origin: result.origin, url: result.url)) }
        catch { error = t("配對連結無效或不屬於所選服務。", "The pairing link is invalid or belongs to another service.") }
    }
    private func prepareCode() {
        let value = code; code = ""; link = ""
        do {
            let origin = try BotServiceOrigin(address)
            let url = try BotPairingLink.validate(origin.value + "/pair#code=" + value, for: origin)
            try accept(Pending(origin: origin, url: url))
        } catch { error = t("請輸入有效的 HTTPS 網址及配對碼。", "Enter a valid HTTPS address and pairing code.") }
    }
    private func prepareEmail() {
        clear()
        do { try accept(Pending(origin: BotServiceOrigin(address), url: nil)) }
        catch { error = t("請輸入有效的 HTTPS 服務網址。", "Enter a valid HTTPS service address.") }
    }
    private func confirm() {
        guard !submitting, !storageUncertain, let item = pending else { return }
        pending = nil; submitting = true
        do {
            let id: UUID
            if let existing {
                guard existing.nativePairing != true, existing.origin == item.origin.value else { throw BotServiceError.stale }
                try workspace.restoreWebProfile(existing.id); id = existing.id
            } else {
                id = try workspace.add(name: item.origin.url.host ?? "woowtechbot", address: item.origin.value, allowLAN: false)
            }
            clear(); dismiss(); open(id, item.url)
        } catch {
            clear(); submitting = false; storageUncertain = true
            error = t("無法確認設定檔是否已儲存。請關閉此畫面並檢查服務清單，再決定是否重試；請使用新配對碼。",
                      "Could not confirm whether the profile was saved. Close this screen and check the services list before retrying; use a new pairing code.")
        }
    }
    private func startScanner() async {
        guard visible, !cameraStarting, !scanning else { return }
        cameraStarting = true; defer { cameraStarting = false }
        guard DataScannerViewController.isSupported else {
            error = t("此裝置無法掃描，請貼上連結。", "Scanning is unavailable. Paste the link instead."); return
        }
        var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        guard visible, !Task.isCancelled else { return }
        guard allowed && DataScannerViewController.isAvailable else {
            error = t("相機無法使用，請檢查權限或貼上連結。", "Camera unavailable. Check permission or paste the link."); return
        }
        error = nil; scanning = true
    }
}
#endif
