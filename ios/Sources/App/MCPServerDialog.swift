#if WOOWTECHBOT
import AssistantMCP
import AssistantModels
import SwiftUI

/// Android McpServerDialog (b3): one dialog adds or edits a server. 名稱, 伺服器位址 in plain text (Q25), the
/// optional access token (not with OAuth), 允許的工具 as one comma-separated line, 使用 OAuth 2.1 登入 with its
/// 登入 (which saves first), the result in one line, 刪除 when editing, and 儲存並測試 / 儲存.
@MainActor
struct MCPServerDialog: View {
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var servers: MCPServers
    /// The server being edited; nil adds one.
    let serverID: UUID?
    let close: () -> Void
    /// The server once saved here, so a second 儲存 edits it instead of adding another.
    @State private var savedID: UUID?
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var allowlist = ""
    @State private var oauth = false
    /// b16: 允許本機／區域網路 HTTP.
    @State private var allowLocal = false
    /// b15: HTTP or SSE.
    @State private var transport = MCPTransportKind.streamableHTTP
    /// b17: 信任伺服器的唯讀註解, off by default like Android.
    @State private var trustAnnotations = false
    @State private var feedback: String?
    /// What the result line is waiting for.
    @State private var waiting: Waiting?
    @FocusState private var focused: Int?

    private enum Waiting { case test, signIn }

    private var server: MCPServers.Server? { (savedID ?? serverID).flatMap { servers.server(id: $0) } }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        BotDialogSurface {
            HStack {
                BotDialogTitle(text: localizer.text(serverID == nil ? .mcpAddServer : .mcpEditTitle))
                if focused != nil {
                    Button { focused = nil } label: {
                        Text(localizer.text(.keyboardDone)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("mcp.dialog.done")
                }
            }
            field(.mcpFieldName, text: $name, focus: 0, id: "mcp.dialog.name")
            MCPTransportPicker(transport: $transport) { feedback = nil }
            field(.mcpFieldURL, text: $url, focus: 1, id: "mcp.dialog.url", isURL: true)
            if !oauth {
                field(.mcpFieldToken, text: $token, focus: 2, id: "mcp.dialog.token", secret: true,
                      prompt: server?.session.hasStoredToken == true ? localizer.text(.mcpTokenStored) : nil)
            }
            field(.mcpFieldAllowlist, text: $allowlist, focus: 3, id: "mcp.dialog.allowlist")
            checkRow(localizer.text(.mcpUseOAuth), isOn: $oauth, id: "mcp.dialog.oauth")
            if oauth {
                Button(localizer.text(.mcpSignIn)) { signIn() }
                    .scaledFont(size: 14.5, weight: .medium).foregroundStyle(palette.accent)
                    .disabled(waiting == .signIn || server?.session.isBusy == true)
                    .padding(.top, 6)
                    .accessibilityIdentifier("mcp.dialog.signIn")
            }
            // The App Store app keeps plain HTTP on this device (C3), so the box says so, as its refusal does.
            checkRow(localizer.text(ModelTransportPolicy.allowsLocalNetworkHTTP ? .mcpAllowLocalHTTP : .mcpAllowThisDeviceHTTP),
                     isOn: $allowLocal, id: "mcp.dialog.allowLocalHTTP")
            checkRow(localizer.text(.mcpTrustAnnotations), isOn: $trustAnnotations, id: "mcp.dialog.trustAnnotations")
            if let server {
                MCPDialogWatcher(session: server.session) { phase, signingIn in react(phase: phase, signingIn: signingIn, server: server) }
            }
            if let feedback {
                Text(verbatim: feedback).scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .accessibilityIdentifier("mcp.dialog.feedback")
            }
            if waiting == .test {
                Text(localizer.text(.mcpTesting)).scaledFont(size: 13).foregroundStyle(palette.secondaryInk).padding(.top, 6)
            }
            if waiting == .signIn {
                Text(localizer.text(.mcpWaitingBrowser)).scaledFont(size: 13).foregroundStyle(palette.secondaryInk).padding(.top, 6)
            }
            if serverID != nil {
                // Android deletes at once (Q6).
                Button(localizer.text(.commonDelete)) {
                    if let id = serverID { servers.delete(id: id) }
                    close()
                }
                .scaledFont(size: 14.5, weight: .medium).foregroundStyle(palette.destructive)
                .disabled(server?.session.isBusy == true || server?.session.isSigningIn == true)
                .padding(.top, 10)
                .accessibilityIdentifier("mcp.dialog.delete")
            }
            HStack(spacing: 8) {
                BotDialogButton(title: localizer.text(.mcpSaveTest), identifier: "mcp.dialog.saveTest") { saveAndTest() }
                BotDialogButton(title: localizer.text(.mcpSave), kind: .confirm, identifier: "mcp.dialog.save") {
                    if save() != nil { close() }
                }
            }
            .padding(.top, 20)
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard let server = serverID.flatMap({ servers.server(id: $0) }) else { return }
        // The server taken over from the single-server version has no name of its own; the list calls it
        // MCP 伺服器, so the dialog starts with that name and 儲存 can keep it.
        name = server.record.name.isEmpty ? localizer.text(.mcpServerDefaultName) : server.record.name
        url = server.session.storedEndpointText() ?? ""
        allowlist = server.session.allowlistText
        oauth = server.session.authMode == .oauth
        allowLocal = server.record.allowLocalHTTP == true
        transport = server.record.transportKind
        trustAnnotations = server.record.serverTrust == .trustAnnotations
    }

    // MARK: Saving

    private var trust: MCPServerTrust { trustAnnotations ? .trustAnnotations : .restricted }

    /// Android save(): checks and saves what the dialog says, then answers with the saved server.
    private func save() -> MCPServers.Server? {
        focused = nil
        feedback = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { feedback = localizer.text(.mcpNameRequired); return nil }
        let typedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = allowlist.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if var server {
            if trimmedName != server.record.name, !servers.rename(id: server.id, to: trimmedName) {
                feedback = servers.errorText.map { localizer.text($0) }
                return nil
            }
            // The choice decides how its endpoint is read, so it goes first (the server gets a new session).
            if (server.record.allowLocalHTTP == true) != allowLocal {
                guard servers.setAllowLocalHTTP(id: server.id, allowLocal), let fresh = servers.server(id: server.id) else {
                    feedback = servers.errorText.map { localizer.text($0) }
                    return nil
                }
                server = fresh
            }
            // b15: the transport picks the session's client, so it goes first too; b17 keeps the session.
            if server.record.transportKind != transport || server.record.serverTrust != trust {
                guard servers.setTransport(id: server.id, transport), servers.setTrust(id: server.id, trust),
                      let fresh = servers.server(id: server.id) else {
                    feedback = servers.errorText.map { localizer.text($0) }
                    return nil
                }
                server = fresh
            }
            let session = server.session
            let typedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            session.endpointDraft = typedURL == (session.storedEndpointText() ?? "") ? "" : typedURL
            session.authDraft = oauth ? .oauth : !typedToken.isEmpty ? .token : session.authMode == .token ? .token : .none
            session.tokenDraft = oauth ? "" : typedToken
            if session.canSave {
                session.saveEndpoint()
                if let error = session.errorText { feedback = localizer.text(error); return nil }
            } else {
                session.endpointDraft = ""; session.tokenDraft = ""
            }
            session.saveAllowlist(names.isEmpty ? nil : names)
            token = ""
            return servers.server(id: server.id)
        }
        let auth: MCPAuthMode = oauth ? .oauth : typedToken.isEmpty ? .none : .token
        guard let id = servers.add(name: trimmedName, endpoint: url, auth: auth, token: oauth ? "" : typedToken,
                                   allowLocalHTTP: allowLocal, transport: transport, trust: trust) else {
            feedback = servers.errorText.map { localizer.text($0) }
            return nil
        }
        savedID = id
        let added = servers.server(id: id)
        added?.session.saveAllowlist(names.isEmpty ? nil : names)
        token = ""
        return added
    }

    /// Android 儲存並測試: saves, then connects and lists the tools; the dialog stays open with one line.
    private func saveAndTest() {
        guard let saved = save() else { return }
        let session = saved.session
        if session.phase == .connected { session.disconnect() }
        guard session.canConnect else {
            feedback = localizer.text(session.errorText ?? session.statusMessage)
            return
        }
        waiting = .test
        session.connect()
    }

    /// Android 登入: saves first, then opens the server's sign-in page.
    private func signIn() {
        guard let saved = save() else { return }
        let session = saved.session
        guard session.canSignIn || session.authMode == .oauth else {
            feedback = localizer.text(session.errorText ?? session.signInMessage)
            return
        }
        waiting = .signIn
        let pages = ModelAccountCallbackPage(localizer: localizer)
        session.signIn(browser: MCPSignInPage.shared, page: { pages.html(failure: $0) })
    }

    private func react(phase: MCPSession.Phase, signingIn: Bool, server: MCPServers.Server) {
        let session = server.session
        switch waiting {
        case .test:
            switch phase {
            case .connected:
                feedback = localizer.text(.mcpTestOK(name: server.record.name, count: session.toolNames.count))
                waiting = nil
            case .failed, .signInRequired, .cancelled, .disconnected:
                feedback = localizer.text(session.errorText ?? session.statusMessage)
                waiting = nil
            default: break
            }
        case .signIn:
            guard !signingIn else { return }
            feedback = session.signInStatus == .signedIn ? localizer.text(.mcpSignInOK)
                : localizer.text(.mcpSignInFailedReason(reason: localizer.text(session.errorText ?? session.signInMessage)))
            waiting = nil
        case nil: break
        }
    }

    // MARK: Fields

    /// Android McpEditorField: the label above an outlined one-line field.
    private func field(_ label: AppText, text: Binding<String>, focus: Int, id: String, isURL: Bool = false,
                       secret: Bool = false, prompt: String? = nil) -> some View {
        let palette = MikaVisualPalette(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            Text(localizer.text(label)).scaledFont(size: 12).foregroundStyle(palette.hintInk)
            Group {
                if secret {
                    // Not a password: iOS must not offer to make or save one (MCPToolsView.mcpSecretEntry).
                    SecureField("", text: text, prompt: prompt.map { Text(verbatim: $0).foregroundColor(palette.hintInk) })
                        .textContentType(.oneTimeCode)
                } else {
                    TextField("", text: text, prompt: prompt.map { Text(verbatim: $0).foregroundColor(palette.hintInk) })
                }
            }
            .keyboardType(isURL ? .URL : .default)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .focused($focused, equals: focus)
            .submitLabel(.done).onSubmit { focused = nil }
            .scaledFont(size: 15.5).foregroundStyle(palette.ink).tint(palette.accent)
            .padding(12)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.hair, lineWidth: 1))
            .accessibilityLabel(localizer.text(label))
            .accessibilityIdentifier(id)
        }
        .padding(.top, 10)
    }

    /// Android ToggleRow: a check box and its words.
    private func checkRow(_ title: String, isOn: Binding<Bool>, id: String) -> some View {
        let palette = MikaVisualPalette(scheme)
        return Button { isOn.wrappedValue.toggle(); feedback = nil } label: {
            HStack(spacing: 10) {
                Image(systemName: isOn.wrappedValue ? "checkmark.square.fill" : "square")
                    .scaledFont(size: 20).foregroundStyle(isOn.wrappedValue ? palette.accent : palette.hintInk)
                    .accessibilityHidden(true)
                Text(title).scaledFont(size: 14.5).foregroundStyle(palette.ink)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// Tells the dialog when its server's connection or sign-in moves on.
private struct MCPDialogWatcher: View {
    @ObservedObject var session: MCPSession
    let changed: (MCPSession.Phase, Bool) -> Void

    var body: some View {
        Color.clear.frame(height: 0)
            .onChange(of: session.phase) { _, phase in changed(phase, session.isSigningIn) }
            .onChange(of: session.isSigningIn) { _, signingIn in changed(session.phase, signingIn) }
            .accessibilityHidden(true)
    }
}
#endif
