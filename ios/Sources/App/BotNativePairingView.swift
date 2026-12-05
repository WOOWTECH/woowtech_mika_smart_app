#if WOOWTECHBOT
import AssistantPersistence
import AVFoundation
import SwiftUI
import UIKit
import VisionKit

#if DEBUG
/// Per-process counts let a device operator verify a successful exchange as
/// a positive control after the pairing sheet closes and is reopened.
@MainActor private final class BotPairAttemptCounts: ObservableObject {
    static let shared = BotPairAttemptCounts()
    @Published private(set) var auth = 0
    @Published private(set) var legacy = 0
    func record(_ attempt: BotPairExchangeAttempt) {
        switch attempt {
        case .authPair: auth += 1
        case .legacyPair: legacy += 1
        }
    }
}
#endif

/// Scanning and manual entry produce the same in-memory confirmation. No
/// service record or request exists until the person confirms the origin.
struct BotNativePairingView: View {
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    let initialOrigin: String?
    let startWithCamera: Bool
    let connected: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var origin: String
    @State private var code = ""
    @State private var link = ""
    @State private var pairedID: UUID?
    @State private var visible = false
    @State private var pending: BotNativeInvitation?
    @State private var attempt: BotNativePairingAttempt?
    @State private var storageNeedsReview = false
    @State private var storageOutcomeUnknown = false
    @State private var scanning = false
    @State private var cameraStarting = false
    @State private var requesting = false
    @State private var started = false
    @State private var error: String?
    @State private var linkError: String?
    @State private var cameraError: String?
    @FocusState private var linkFocused: Bool
    @FocusState private var originFocused: Bool
    @FocusState private var codeFocused: Bool
    #if DEBUG
    @ObservedObject private var pairCounts = BotPairAttemptCounts.shared
    #endif
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    init(workspace: BotWorkspaceStore, localizer: AppLocalizer, initialOrigin: String? = nil,
         startWithCamera: Bool = false, connected: @escaping (UUID) -> Void) {
        self.workspace = workspace; self.localizer = localizer; self.initialOrigin = initialOrigin
        self.startWithCamera = startWithCamera; self.connected = connected
        #if DEBUG && targetEnvironment(simulator)
        let prepared = try? BotNativePairingUITestFixture.preparedHistoryInvitation(arguments: ProcessInfo.processInfo.arguments)
        _origin = State(initialValue: initialOrigin ?? prepared?.origin ?? "")
        _code = State(initialValue: prepared?.code ?? "")
        #else
        _origin = State(initialValue: initialOrigin ?? "")
        #endif
    }

    var body: some View {
        let palette = MikaVisualPalette(scheme, look: .sheet)
        VStack(spacing: 0) {
            HStack {
                Text(t("連線至電腦", "Connect to computer"))
                    .scaledFont(size: 20, weight: .semibold).foregroundStyle(palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if linkFocused || originFocused || codeFocused {
                    Button {
                        linkFocused = false; originFocused = false; codeFocused = false
                    } label: {
                        Text(localizer.text(.keyboardDone))
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("bot.nativePair.keyboardDone")
                }
                Button {
                    if !requesting { clear(); dismiss() }
                } label: {
                    Image(systemName: "xmark").foregroundStyle(palette.ink)
                        .frame(width: 44, height: 44).background(palette.surface, in: Circle())
                }.buttonStyle(.plain).disabled(requesting)
                    .accessibilityLabel(t("關閉", "Close")).accessibilityIdentifier("bot.nativePair.cancel")
            }.padding(.horizontal, 16).padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let pairedID {
                        successCard(pairedID, palette: palette)
                    } else {
                        scannerCard(palette: palette)
                        if let cameraError {
                            Text(cameraError).scaledFont(size: 13).foregroundStyle(palette.destructive)
                                .accessibilityIdentifier("bot.nativePair.cameraError")
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(t("或貼上連結", "Or paste a link")).scaledFont(size: 14).foregroundStyle(palette.secondaryInk)
                            BotTextField(label: t("配對連結", "Pairing link"), text: $link,
                                         identifier: "bot.nativePair.link", keyboard: .URL, secure: true, focus: $linkFocused)
                            HStack {
                                PasteButton(payloadType: String.self) { values in
                                    guard !requesting, pending == nil, let value = values.first else { return }
                                    prepareScan(value)
                                }
                                .accessibilityIdentifier("bot.nativePair.paste")
                                .disabled(requesting || pending != nil)
                                BotPillButton(title: t("使用連結", "Use link"), enabled: !requesting && !link.isEmpty,
                                              identifier: "bot.nativePair.useLink") {
                                    let value = link; link = ""; prepareScan(value)
                                }
                            }
                            Text(t("在電腦上拷貝連結，然後貼到這裡。", "Copy the link on your computer, then paste it here."))
                                .scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
                            if let linkError {
                                Text(linkError).scaledFont(size: 13).foregroundStyle(palette.destructive)
                                    .accessibilityIdentifier("bot.nativePair.error")
                            }
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(t("或輸入伺服器配對碼", "Or type a server code"))
                                .scaledFont(size: 14).foregroundStyle(palette.secondaryInk)
                            BotTextField(label: t("伺服器 HTTPS 網址", "Server HTTPS address"), text: $origin,
                                         identifier: "bot.nativePair.origin", keyboard: .URL, focus: $originFocused)
                            BotTextField(label: t("12 碼配對碼", "12-character pairing code"), text: $code,
                                         identifier: "bot.nativePair.code", secure: true, focus: $codeFocused)
                            Text(t("輸入伺服器配對頁面上的 12 碼代碼。", "Enter the 12-character code from the server pairing page."))
                                .scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
                            BotPillButton(title: t("連線", "Connect"), primary: true,
                                          enabled: !requesting && !origin.isEmpty && !code.isEmpty,
                                          identifier: "bot.nativePair.manual") { prepareManual() }
                        }
                        if let error {
                            Text(error).scaledFont(size: 13).foregroundStyle(palette.destructive)
                                .accessibilityIdentifier("bot.nativePair.error")
                        }
                        if storageNeedsReview {
                            BotPillButton(title: t("重新讀取已存連線", "Reload saved connections"), enabled: !requesting,
                                          identifier: "bot.nativePair.reloadStorage") { reloadStorage() }
                        }
                    }
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-UITestNativePairDiagnostics") {
                        Text("authPair=\(pairCounts.auth) legacyPair=\(pairCounts.legacy)")
                            .font(.caption).accessibilityIdentifier("bot.nativePair.attemptCounts")
                    }
                    #endif
                }
                .frame(maxWidth: 600, alignment: .leading).padding(16)
                .frame(maxWidth: .infinity)
            }.scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("bot.nativePair.scroll")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.background.ignoresSafeArea())
        .presentationDetents([.large]).presentationDragIndicator(.hidden)
        .interactiveDismissDisabled(requesting)
        .onAppear { visible = true }
        .task {
            if !started {
                started = true
                if startWithCamera || AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                    await startScanner()
                }
            }
        }
        .botDialog(isPresented: pending != nil, dismiss: { if !requesting { clear() } }) {
            BotDialogSurface {
                BotDialogTitle(text: t("連線至此伺服器？", "Connect to this server?"))
                BotDialogBody(text: pending?.origin.value ?? "")
                if let error { Text(error).scaledFont(size: 13).foregroundStyle(palette.destructive).accessibilityIdentifier("bot.nativePair.confirmError") }
                HStack(spacing: 10) {
                    BotDialogButton(title: t("取消", "Cancel"), identifier: "bot.nativePair.confirmCancel") { if !requesting { clear() } }
                        .disabled(requesting)
                    BotDialogButton(title: requesting ? t("連線中…", "Connecting…") : t("確認連線", "Connect"),
                                    kind: .confirm, identifier: "bot.nativePair.confirm") { redeem() }
                        .disabled(requesting)
                }.padding(.top, 24)
            }
        }
        .onDisappear { visible = false; scanning = false; if !requesting { clear() } }
    }

    private func scannerCard(palette: MikaVisualPalette) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if scanning {
                    BotQRScanner { raw in
                        scanning = false
                        if let raw { prepareScan(raw) }
                        else if visible { cameraError = t("無法使用相機，請確認權限後重試。", "Camera unavailable. Check permission and try again.") }
                    }.accessibilityIdentifier("bot.nativePair.cameraPreview")
                } else {
                    Button { Task { await startScanner() } } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 42))
                            Text(t("開啟相機掃描", "Open camera to scan")).scaledFont(size: 14)
                        }.foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }.buttonStyle(.plain).disabled(requesting)
                        .accessibilityIdentifier("bot.nativePair.scan")
                }
            }.frame(height: 210).clipped()
            Text(t("掃描電腦上的 QR 碼：woowtechbot → 設定 → 手機。", "Scan the QR code on your computer: woowtechbot → Settings → Phone."))
                .scaledFont(size: 14).foregroundStyle(palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                .padding(16).background(palette.surface)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityIdentifier("bot.nativePair.scannerCard")
    }

    private func successCard(_ id: UUID, palette: MikaVisualPalette) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark").font(.system(size: 26, weight: .medium))
                .foregroundStyle(Color.green).frame(width: 60, height: 60)
                .background(Color.green.opacity(0.12), in: Circle()).accessibilityHidden(true)
            Text(t("已與 woowtechbot 配對", "Paired with woowtechbot"))
                .scaledFont(size: 22, weight: .medium).foregroundStyle(palette.ink).multilineTextAlignment(.center)
                .accessibilityIdentifier("bot.nativePair.success")
            Text(t("已連線", "Connected")).scaledFont(size: 15).foregroundStyle(palette.secondaryInk)
            BotPillButton(title: t("繼續", "Continue"), primary: true, identifier: "bot.nativePair.continue") {
                dismiss(); connected(id)
            }
        }.padding(28).frame(maxWidth: .infinity)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func clear() { attempt?.cancel(); attempt = nil; code = ""; link = ""; pending = nil }
    private func reloadStorage() {
        guard !requesting else { return }
        clear()
        do {
            try workspace.prepareNativePairing(); storageNeedsReview = false
            // Readable local storage alone does not settle a previous exchange.
            error = storageOutcomeUnknown
                ? t("已重新讀取本機資料。若服務清單沒有這次連線，請先在伺服器檢查並移除未確認的裝置，再產生新碼。",
                    "Local data was reloaded. If this connection is absent from the service list, review and remove the unconfirmed device on the server before generating a new code.")
                : nil
        }
        catch { storageNeedsReview = true; self.error = storageMessage }
    }
    private var storageMessage: String {
        t("無法確認已存連線，原有資料保留。請解鎖裝置後重新讀取；這不會重新兌換配對碼。",
          "Saved connections could not be checked. Existing data is preserved. Unlock and reload; this does not exchange the pairing code again.")
    }
    private func prepareManual() {
        guard visible, !requesting, pending == nil, pairedID == nil else { return }
        linkError = nil
        do {
            let candidate = try BotNativeInvitation.manual(origin: origin, code: code)
            if let initialOrigin, try BotServiceOrigin(initialOrigin).value != candidate.origin.value { throw BotServiceError.invalidAddress }
            scanning = false; pending = candidate; attempt = BotNativePairingAttempt(candidate); code = ""; link = ""; error = nil
        }
        catch { self.error = t("請輸入有效 HTTPS 伺服器網址和 12 碼配對碼。", "Enter a valid HTTPS server and 12-character pairing code.") }
    }
    private func prepareScan(_ raw: String) {
        guard visible, !requesting, pending == nil, pairedID == nil else { return }
        link = ""; error = nil
        do {
            let candidate = try BotNativeInvitation.parse(raw)
            if let initialOrigin, try BotServiceOrigin(initialOrigin).value != candidate.origin.value { throw BotServiceError.invalidAddress }
            scanning = false; pending = candidate; attempt = BotNativePairingAttempt(candidate); origin = candidate.origin.value; code = ""; link = ""; linkError = nil; error = nil
        } catch { linkError = t("配對連結或 QR 格式不正確，或不屬於目前伺服器。", "The pairing link or QR is invalid or belongs to a different server.") }
    }
    private func startScanner() async {
        guard visible, !requesting, !scanning, !cameraStarting, pending == nil, pairedID == nil else { return }
        cameraStarting = true
        defer { cameraStarting = false }
        guard DataScannerViewController.isSupported else {
            cameraError = t("此裝置無法掃描，請改用連結或手動配對碼。", "Scanning is unavailable. Use a link or enter the code manually."); return
        }
        var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        guard visible, !Task.isCancelled, pending == nil, pairedID == nil else { return }
        guard allowed && DataScannerViewController.isAvailable else {
            cameraError = t("請在系統設定允許相機，或改用連結或手動配對碼。", "Allow camera access in Settings, or use a link or code."); return
        }
        cameraError = nil; scanning = true
    }
    private func redeem() {
        guard !requesting, let invitation = pending, let attempt else { return }
        do { try workspace.prepareNativePairing(); storageNeedsReview = false }
        catch { clear(); storageNeedsReview = true; self.error = storageMessage; return }
        guard workspace.available, workspace.services.count < 20 else {
            error = t("無法儲存連線，請確認服務數量及裝置儲存狀態。", "Cannot save the connection. Check device storage and the service limit."); return
        }
        let name = invitation.origin.url.host ?? "woowtechbot"
        guard let record = try? BotServiceRecord(name: name, address: invitation.origin.value) else {
            error = t("伺服器網址無效。", "Invalid server address."); return
        }
        requesting = true; error = nil; storageOutcomeUnknown = false
        Task { @MainActor in
            let http: BotNativeHTTP
            #if DEBUG && targetEnvironment(simulator)
            do {
                // This view's only simulator entry is the fully isolated diagnostic
                // fixture. A missing fixture is never permission to use live HTTP.
                guard let fixture = try BotNativePairingUITestFixture.http(arguments: ProcessInfo.processInfo.arguments, origin: invitation.origin) else {
                    throw BotNativePairingUITestFixture.Invalid.arguments
                }
                http = fixture
            } catch {
                requesting = false
                self.error = t("連線未完成。請檢查網路後重試。", "Connection failed. Check the network and retry.")
                return
            }
            #else
            http = BotNativeHTTP()
            #endif
            var didRedeem = false
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-UITestNativePairDiagnostics") {
                http.exchangeAttemptObserver = { attempt in
                    BotPairAttemptCounts.shared.record(attempt)
                }
            }
            #endif
            do {
                let credential = try await attempt.redeem(label: UIDevice.current.model + " · 渥屋助理", http: http)
                didRedeem = true
                do {
                    let verified = try await BotNativeVerification.connection(origin: invitation.origin, credential: credential, http: http)
                    guard visible else { throw CancellationError() }
                    let id: UUID
                    do { id = try workspace.installNative(record, verified: verified) }
                    catch BotNativeError.storageRecoveryRequired { throw BotNativeError.storageRecoveryRequired }
                    catch { throw BotNativeError.storage }
                    clear(); scanning = false; requesting = false; pairedID = id
                } catch {
                    // Do not revoke a credential whose local publication may have
                    // succeeded. A local-only review must resolve that state first.
                    if error as? BotNativeError == .storageRecoveryRequired { throw error }
                    _ = try? await http.request(origin: invitation.origin, path: "/api/auth/logout", method: "POST",
                                                body: Data("{}".utf8), token: credential.token)
                    throw error
                }
            } catch {
                requesting = false; clear() // Every finished exchange requires a new confirmation/input.
                switch error {
                case BotNativeError.storageRecoveryRequired:
                    storageNeedsReview = true; storageOutcomeUnknown = true
                    self.error = t("保存結果尚未確認，資料已保留，未自動登出或重送。請先重新讀取已存連線；若仍無法恢復，請在伺服器檢查此裝置後使用新碼。",
                                   "Saving could not be confirmed. Data is preserved; no automatic logout or resend occurred. Reload saved connections first. If recovery still fails, review this device on the server before using a new code.")
                case BotNativeError.pairingOutcomeUnknown:
                    self.error = t("配對結果不明，這個一次性碼可能已使用。請先在伺服器檢查並移除未確認的裝置，再產生新碼；App 不會自動重送。",
                                   "Pairing outcome is unknown; the one-use code may have been consumed. Review and remove any unconfirmed device on the server, then generate a new code. The App will not resend automatically.")
                case BotNativeError.storage:
                    storageNeedsReview = true
                    self.error = t("無法安全保存連線。請重新讀取已存連線；若無法確認登出，請在伺服器移除此裝置後產生新碼。",
                                   "Could not securely save the connection. Reload saved connections. If logout is unconfirmed, remove this device on the server and generate a new code.")
                case _ where didRedeem:
                    self.error = t("配對碼已兌換，但伺服器連線驗證未完成，尚未加入服務。請產生新碼後重試。",
                                   "The code was redeemed, but the server connection could not be verified. No service was added. Generate a new code to retry.")
                case BotNativeError.rejected: self.error = t("配對碼無效、已使用或已過期，請產生新碼後重試。", "The code is invalid, used or expired. Generate a new code.")
                case BotNativeError.rateLimited: self.error = t("嘗試次數過多，請稍後再試。", "Too many attempts. Try again later.")
                case BotNativeError.tls: self.error = t("無法驗證伺服器的安全連線，請檢查憑證與網址。", "The secure connection could not be verified. Check the certificate and address.")
                default: self.error = t("連線未完成。請確認伺服器上的裝置狀態後使用新配對碼。", "Connection was not completed. Review the device on the server before using a new pairing code.")
                }
            }
        }
    }
}
#endif
