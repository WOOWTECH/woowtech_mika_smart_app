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
    @State private var pending: BotNativeInvitation?
    @State private var scanning = false
    @State private var requesting = false
    @State private var started = false
    @State private var error: String?
    #if DEBUG
    @ObservedObject private var pairCounts = BotPairAttemptCounts.shared
    #endif
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    init(workspace: BotWorkspaceStore, localizer: AppLocalizer, initialOrigin: String? = nil,
         startWithCamera: Bool = false, connected: @escaping (UUID) -> Void) {
        self.workspace = workspace; self.localizer = localizer; self.initialOrigin = initialOrigin
        self.startWithCamera = startWithCamera; self.connected = connected
        _origin = State(initialValue: initialOrigin ?? "")
    }

    var body: some View {
        let palette = MikaVisualPalette(scheme, look: .sheet)
        BotSheetScaffold(title: t("連接 woowtechbot", "Connect woowtechbot"), closeLabel: t("取消", "Cancel"),
                         closeIdentifier: "bot.nativePair.cancel", close: { if !requesting { clear(); dismiss() } }) {
            BotCard {
                BotSettingsRow(title: t("掃描 QR", "Scan QR"), symbol: "camera", enabled: !requesting,
                               identifier: "bot.nativePair.scan") { Task { await startScanner() } }
            }
            BotSectionLabel(text: t("或手動輸入", "Or enter manually"))
            BotTextField(label: t("伺服器 HTTPS 網址", "Server HTTPS address"), text: $origin,
                         identifier: "bot.nativePair.origin", keyboard: .URL)
            BotTextField(label: t("配對碼", "Pairing code"), text: $code,
                         identifier: "bot.nativePair.code", secure: true)
            BotPillButton(title: t("繼續", "Continue"), enabled: !requesting && !origin.isEmpty && !code.isEmpty,
                          identifier: "bot.nativePair.manual") { prepareManual() }
            if let error {
                Text(error).scaledFont(size: 13).foregroundStyle(palette.destructive).padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("bot.nativePair.error")
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-UITestNativePairDiagnostics") {
                Text("authPair=\(pairCounts.auth) legacyPair=\(pairCounts.legacy)")
                    .font(.caption).accessibilityIdentifier("bot.nativePair.attemptCounts")
            }
            #endif
        }
        .interactiveDismissDisabled(requesting)
        .task {
            if startWithCamera && !started { started = true; await startScanner() }
        }
        .fullScreenCover(isPresented: $scanning) {
            NavigationStack {
                BotQRScanner { raw in
                    scanning = false
                    if let raw { prepareScan(raw) }
                    else { error = t("無法使用相機，請確認權限後重試。", "Camera unavailable. Check permission and try again.") }
                }.ignoresSafeArea(edges: .bottom)
                    .navigationTitle(t("掃描配對 QR", "Scan pairing QR"))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("取消", "Cancel")) { scanning = false } } }
            }
        }
        .botDialog(isPresented: pending != nil && !scanning, dismiss: { if !requesting { pending = nil } }) {
            BotDialogSurface {
                BotDialogTitle(text: t("連線至此伺服器？", "Connect to this server?"))
                BotDialogBody(text: pending?.origin.value ?? "")
                if let error { Text(error).scaledFont(size: 13).foregroundStyle(palette.destructive).accessibilityIdentifier("bot.nativePair.confirmError") }
                HStack(spacing: 10) {
                    BotDialogButton(title: t("取消", "Cancel"), identifier: "bot.nativePair.confirmCancel") { if !requesting { pending = nil } }
                        .disabled(requesting)
                    BotDialogButton(title: requesting ? t("連線中…", "Connecting…") : t("確認連線", "Connect"),
                                    kind: .confirm, identifier: "bot.nativePair.confirm") { redeem() }
                        .disabled(requesting)
                }.padding(.top, 24)
            }
        }
        .onDisappear { if !requesting { clear() } }
    }

    private func clear() { code = ""; pending = nil }
    private func prepareManual() {
        do {
            let candidate = try BotNativeInvitation.manual(origin: origin, code: code)
            if let initialOrigin, try BotServiceOrigin(initialOrigin).value != candidate.origin.value { throw BotServiceError.invalidAddress }
            pending = candidate; code = ""; error = nil
        }
        catch { self.error = t("請輸入有效 HTTPS 伺服器網址和 12 碼配對碼。", "Enter a valid HTTPS server and 12-character pairing code.") }
    }
    private func prepareScan(_ raw: String) {
        do {
            let candidate = try BotNativeInvitation.parse(raw)
            if let initialOrigin, try BotServiceOrigin(initialOrigin).value != candidate.origin.value { throw BotServiceError.invalidAddress }
            pending = candidate; origin = candidate.origin.value; code = ""; error = nil
        } catch { self.error = t("QR 格式不正確，或不屬於目前伺服器。", "The QR is invalid or belongs to a different server.") }
    }
    private func startScanner() async {
        guard !requesting, !scanning else { return }
        guard DataScannerViewController.isSupported else {
            error = t("此裝置無法掃描，請改用手動配對碼。", "Scanning is unavailable. Enter the code manually."); return
        }
        var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        guard allowed && DataScannerViewController.isAvailable else {
            error = t("請在系統設定允許相機，或改用手動配對碼。", "Allow camera access in Settings, or enter the code manually."); return
        }
        error = nil; scanning = true
    }
    private func redeem() {
        guard !requesting, let invitation = pending else { return }
        guard workspace.available, workspace.services.count < 20 else {
            error = t("無法儲存連線，請確認服務數量及裝置儲存狀態。", "Cannot save the connection. Check device storage and the service limit."); return
        }
        let name = invitation.origin.url.host ?? "woowtechbot"
        guard let record = try? BotServiceRecord(name: name, address: invitation.origin.value) else {
            error = t("伺服器網址無效。", "Invalid server address."); return
        }
        requesting = true; error = nil
        Task { @MainActor in
            let http = BotNativeHTTP()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-UITestNativePairDiagnostics") {
                http.exchangeAttemptObserver = { attempt in
                    BotPairAttemptCounts.shared.record(attempt)
                }
            }
            #endif
            do {
                let credential = try await BotNativePairing.redeem(invitation, label: UIDevice.current.model + " · 渥屋助理", http: http)
                do {
                    let id = try workspace.installNative(record, credential: credential)
                    clear(); requesting = false; dismiss(); connected(id)
                } catch {
                    _ = try? await http.request(origin: invitation.origin, path: "/api/auth/logout", method: "POST",
                                                body: Data("{}".utf8), token: credential.token)
                    throw BotNativeError.storage
                }
            } catch {
                requesting = false
                switch error {
                case BotNativeError.rejected: self.error = t("配對碼無效、已使用或已過期，請產生新碼後重試。", "The code is invalid, used or expired. Generate a new code.")
                case BotNativeError.rateLimited: self.error = t("嘗試次數過多，請稍後再試。", "Too many attempts. Try again later.")
                case BotNativeError.tls: self.error = t("無法驗證伺服器的安全連線，請檢查憑證與網址。", "The secure connection could not be verified. Check the certificate and address.")
                case BotNativeError.storage: self.error = t("無法安全保存連線，請重試；若無法確認登出，請在伺服器移除此裝置。", "Could not securely save the connection. If logout is unconfirmed, remove this device on the server.")
                default: self.error = t("連線未完成。請檢查網路；若配對碼已使用，請產生新碼。", "Connection failed. Check the network; generate a new code if it was used.")
                }
            }
        }
    }
}
#endif
