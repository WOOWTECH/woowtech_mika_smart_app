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
                    profileButton(profile)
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
    private func profileButton(_ profile: BotServiceRecord) -> some View {
        Button {
            do {
                try workspace.restoreWebProfile(profile.id)
                if close == nil { dismiss() }
                open(profile.id, nil)
            } catch { self.error = true }
        } label: {
            VStack(alignment: .leading) {
                Text(profile.name)
                Text(String(profile.profileID.uuidString.suffix(8)) + " · " +
                     t("登入狀態由網站顯示", "Sign-in status is shown by the website"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.accessibilityIdentifier("bot.webProfile.\(profile.id)")
    }

}

/// Play's BotWebEntryActivity (0.1.37-play.10, e1606772): the one "add service" screen, in its order — the title and notice,
/// the address, email sign-in, existing website profiles, then the pairing code (a link, a QR scan or address + code), the
/// error and Cancel. Website authentication is performed only by the selected service's page; no record is created here
/// until a website is opened.
struct BotWebConnectView: View {
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    /// Play `fixed` (EXTRA_SERVICE): this service's own entry, from its manage sheet.
    var existing: BotServiceRecord? = nil
    /// The origin is locked; with no `existing` service it is Play's `native` case (a native connection's website profile).
    var fixedOrigin: String? = nil
    let open: (UUID, URL?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var address = ""
    @State private var code = ""
    @State private var link = ""
    @State private var pending: Pending?
    @State private var error: AppText?
    @State private var busy = false
    @State private var scanning = false
    @State private var cameraStarting = false
    @State private var visible = false
    /// Play `stagedServiceId`: a retry after a failed launch reuses the profile it already created.
    @State private var stagedID: UUID?
    @FocusState private var addressFocused: Bool
    @FocusState private var linkFocused: Bool
    @FocusState private var codeFocused: Bool
    private struct Pending { let origin: BotServiceOrigin; let url: URL }
    init(workspace: BotWorkspaceStore, localizer: AppLocalizer, existing: BotServiceRecord? = nil,
         fixedOrigin: String? = nil, open: @escaping (UUID, URL?) -> Void) {
        self.workspace = workspace; self.localizer = localizer; self.existing = existing
        self.fixedOrigin = fixedOrigin; self.open = open
    }
    private func t(_ text: AppText) -> String { localizer.text(text) }
    private var lockedOrigin: String? { existing?.origin ?? fixedOrigin }
    private var native: Bool { existing == nil && fixedOrigin != nil }
    /// Website profiles only (a native record has no website session to open).
    private func profiles(for origin: String?) -> [BotServiceRecord] {
        guard let origin else { return [] }
        return workspace.services.filter { $0.nativePairing != true && $0.nativeVerified != true && $0.origin == origin }
    }
    private var parsedOrigin: String? { try? BotServiceOrigin(address.trimmingCharacters(in: .whitespacesAndNewlines)).value }
    private func label(_ service: BotServiceRecord) -> String { String(service.id.uuidString.suffix(8)) + " · " + service.name }

    var body: some View {
        let palette = MikaVisualPalette(scheme, look: .sheet)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(t(.botWebEntryTitle)).scaledFont(size: 24).foregroundStyle(palette.ink)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("bot.webPair.title")
                    paragraph(t(.botWebEntryNotice), palette)
                    if native, let lockedOrigin { paragraph(t(.botWebEntryNativeNotice(origin: lockedOrigin)), palette) }
                    if let lockedOrigin {
                        Text(verbatim: lockedOrigin).scaledFont(size: 16).foregroundStyle(palette.ink).textSelection(.enabled)
                            .accessibilityIdentifier("bot.webPair.origin")
                    } else {
                        BotTextField(label: t(.botWebEntryAddress), text: $address, identifier: "bot.webPair.address",
                                     keyboard: .URL, focus: $addressFocused)
                            .onChange(of: address) { _, value in if value.count > Self.maxURL { address = String(value.prefix(Self.maxURL)) } }
                    }
                    section(t(.botWebEntryEmailTitle), palette)
                    paragraph(t(.botWebEntryEmailHelp), palette)
                    BotPillButton(title: t(native ? .botWebEntryEmailNewProfile : .botWebEntryEmailOpen), enabled: !busy,
                                  identifier: "bot.webPair.email") { openEmail() }
                    let alternatives = profiles(for: lockedOrigin ?? parsedOrigin).filter { $0.id != existing?.id }
                    if !alternatives.isEmpty {
                        paragraph(t(.botWebEntryExistingProfiles), palette)
                        ForEach(alternatives) { service in
                            BotPillButton(title: label(service), enabled: !busy, identifier: "bot.webPair.profile.\(service.id)") {
                                launch(service.origin, url: nil, service: service)
                            }
                        }
                    }
                    section(t(.botWebEntryPairTitle), palette)
                    paragraph(t(.botWebEntryPairHelp), palette)
                    BotTextField(label: t(.botWebEntryLinkPlaceholder), text: $link, identifier: "bot.webPair.link",
                                 secure: true, focus: $linkFocused)
                        .onChange(of: link) { _, value in if value.count > Self.maxURL { link = String(value.prefix(Self.maxURL)) } }
                    BotPillButton(title: t(.botWebEntryLinkContinue), enabled: !busy && !blank(link), identifier: "bot.webPair.useLink") {
                        acceptLink(link.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    if scanning {
                        BotQRScanner { raw in scanning = false; if let raw { acceptLink(raw) } }
                            .frame(height: 210).clipShape(RoundedRectangle(cornerRadius: 9))
                            .accessibilityIdentifier("bot.webPair.camera")
                    } else {
                        BotPillButton(title: t(.botWebEntryScanQr), enabled: !busy, identifier: "bot.webPair.scan") {
                            Task { await startScanner() }
                        }
                    }
                    BotTextField(label: t(.botWebEntryCode), text: $code, identifier: "bot.webPair.code", secure: true, focus: $codeFocused)
                        .onChange(of: code) { _, value in if value.count > 256 { code = String(value.prefix(256)) } }
                    BotPillButton(title: t(.botWebEntryPairContinue), enabled: !busy && !blank(code), identifier: "bot.webPair.useCode") {
                        acceptCode()
                    }
                    if let error {
                        Text(t(error)).scaledFont(size: 14).foregroundStyle(palette.destructive)
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("bot.webPair.error")
                    }
                    Button { clear(); dismiss() } label: {
                        Text(t(.botWebEntryCancel)).scaledFont(size: 14, weight: .medium).foregroundStyle(palette.accent)
                            .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("bot.webPair.close")
                }
                .frame(maxWidth: 600, alignment: .leading).padding(20)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                // iOS only: a software keyboard has no back key to put it away (Android hides it with Back).
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(localizer.language == .english ? "Done" : "完成") {
                        addressFocused = false; linkFocused = false; codeFocused = false
                    }.accessibilityIdentifier("bot.webPair.keyboardDone")
                }
            }
            .onAppear { visible = true; address = lockedOrigin ?? "" }
            .onDisappear { visible = false; scanning = false; clear() }
            .alert(t(.botWebEntryPairConfirmTitle), isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                if let pairing = pending {
                    ForEach(existing == nil ? profiles(for: pairing.origin.value) : []) { service in
                        Button(label(service)) { pending = nil; launch(pairing.origin.value, url: pairing.url, service: service) }
                    }
                    Button(t(existing == nil ? .botWebEntryPairSeparate : .botWebEntryPairContinue)) {
                        pending = nil; launch(pairing.origin.value, url: pairing.url, service: nil)
                    }
                }
                Button(t(.botWebEntryCancel), role: .cancel) { pending = nil }
            } message: {
                if let pairing = pending {
                    let choices = existing == nil && !profiles(for: pairing.origin.value).isEmpty
                    Text(t(.botWebEntryPairConfirm(origin: pairing.origin.value)) + (choices ? "\n\n" + t(.botWebEntryPairExisting) : ""))
                }
            }
        }
    }

    /// Play BotOrigin.MAX_URL.
    static let maxURL = 2048
    private func blank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func paragraph(_ text: String, _ palette: MikaVisualPalette) -> some View {
        Text(text).scaledFont(size: 16).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
    }
    private func section(_ text: String, _ palette: MikaVisualPalette) -> some View {
        Text(text).scaledFont(size: 16, weight: .medium).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
    }
    private func clear() { link = ""; code = ""; pending = nil }

    /// Play `accept`: the inputs are consumed; a pairing for another origin than a locked one is not offered.
    private func accept(_ pairing: Pending?) {
        link = ""; code = ""
        let lock = lockedOrigin.flatMap { try? BotServiceOrigin($0).value }
        pending = pairing.flatMap { lockedOrigin == nil || $0.origin.value == lock ? $0 : nil }
        error = pending == nil ? .botWebEntryQrInvalid : nil
        if pending != nil { scanning = false; addressFocused = false; linkFocused = false; codeFocused = false }
    }
    private func acceptLink(_ raw: String) {
        guard !busy else { return }
        accept((try? BotPairingLink.invitation(raw)).map { Pending(origin: $0.origin, url: $0.url) })
    }
    /// Play BotWebPairing.manual: `<origin>/pair#code=<code>`, both trimmed.
    private func acceptCode() {
        guard !busy else { return }
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: Pending? = {
            guard let origin = try? BotServiceOrigin(address.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let url = try? BotPairingLink.validate(origin.value + "/pair#code=" + value, for: origin) else { return nil }
            return Pending(origin: origin, url: url)
        }()
        accept(candidate)
    }
    /// Play opens the website straight away for email sign-in; no pairing code is involved.
    private func openEmail() {
        guard let origin = try? BotServiceOrigin(address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            error = .botWebEntryInvalidHttps; return
        }
        launch(origin.value, url: nil, service: nil)
    }
    /// Play `open`: the chosen website profile, this screen's own service, the profile a failed attempt staged, or a new one.
    private func launch(_ origin: String, url: URL?, service chosen: BotServiceRecord?) {
        guard !busy else { return }
        busy = true
        do {
            let canonical = try BotServiceOrigin(origin).value
            if let lockedOrigin, try BotServiceOrigin(lockedOrigin).value != canonical { throw BotServiceError.invalidAddress }
            let staged: BotServiceRecord? = stagedID.flatMap { stagedRecordID in
                workspace.services.first { $0.id == stagedRecordID && $0.origin == canonical }
            }
            let id: UUID
            if let service = chosen ?? existing ?? staged {
                guard service.nativePairing != true, service.origin == canonical else { throw BotServiceError.stale }
                try workspace.restoreWebProfile(service.id); id = service.id
                if !service.enabled { try workspace.setEnabled(service.id, true) }
            } else {
                let host = URL(string: canonical)?.host ?? "woowtechbot"
                id = try workspace.add(name: String(host.prefix(80)), address: canonical, allowLAN: false)
                stagedID = id
            }
            clear(); dismiss(); open(id, url)
        } catch {
            clear(); busy = false
            self.error = .botWebEntryActionError
        }
    }
    /// The existing iOS scanner (VisionKit, the camera permission the app already declares) in place of Google's code scanner.
    private func startScanner() async {
        guard visible, !busy, !cameraStarting, !scanning else { return }
        cameraStarting = true; defer { cameraStarting = false }
        guard DataScannerViewController.isSupported else { error = .botWebEntryQrFailed; return }
        var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        guard visible, !Task.isCancelled else { return }
        guard allowed && DataScannerViewController.isAvailable else { error = .botWebEntryQrFailed; return }
        error = nil; scanning = true
    }
}
#endif
