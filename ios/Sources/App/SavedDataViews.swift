import AssistantBrowser
import SwiftUI
import WebKit

/// A success notice belongs to the operation that actually completed while this page was visible.
@MainActor
final class WebsiteSignInClearFeedback: ObservableObject {
    @Published var notice: String?
    @Published private(set) var failed = false
    private var operation: UUID?

    func start(notice success: String, perform: (@escaping (Bool) -> Void) -> Void) {
        guard operation == nil else { return }
        let id = UUID()
        operation = id; notice = nil; failed = false
        perform { [weak self] succeeded in
            guard let self, self.operation == id else { return }
            self.operation = nil
            if succeeded { self.notice = success } else { self.failed = true }
        }
    }

    func invalidate() { operation = nil; notice = nil; failed = false }
}

/// Play's 網站登入 page (WebSitesSection): every site the built-in browser knows
/// (signed in to here, or visited by a web task; b13), signed-in ones first, each
/// with its state, a recent check or block, and its last visit; open its sign-in,
/// sign out of one (clear its data after a check or block), or sign out of all.
/// Memory pushes it, as Android does (`openSite` opens a site in the browser);
/// the browser can still show it on its own (`openSite` nil), with 完成.
/// Removing a site's data runs in BrowserWorkspace with its own data store.
@MainActor
struct WebsiteSignInsView: View {
    @ObservedObject var workspace: BrowserWorkspace
    var openSite: ((URL) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.dismiss) private var dismiss
    @State private var picked: BrowserSignInSite?
    @State private var confirmAll = false
    @StateObject private var clearFeedback = WebsiteSignInClearFeedback()

    private var copy: MemoryDataCopy { MemoryDataCopy(language: localizer.language) }
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }

    var body: some View {
        if openSite == nil {
            NavigationStack {
                page.toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(copy.text(.done)) { dismiss() }.accessibilityIdentifier("signIns.close")
                    }
                }
            }
        } else {
            page
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MikaSettingsCard {
                    VStack(spacing: 0) {
                        if workspace.signInSites.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(localizer.text(.sitesNone)).scaledFont(size: 15.5).foregroundStyle(palette.ink)
                                Text(localizer.text(.sitesNoneDetail)).scaledFont(size: 13).foregroundStyle(palette.hint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("signIns.empty")
                            divider
                        }
                        if clearFeedback.failed {
                            let error = workspace.errorText
                            Text(error == .browserSaveError || error == .browserSaveUnavailable
                                 ? copy.text(.signInsSaveFailed)
                                 : localizer.text(error ?? .browserClearRemaining))
                                .foregroundStyle(palette.bad)
                                .padding(.horizontal, 16).padding(.vertical, 12)
                                .accessibilityIdentifier("signIns.clearError")
                            divider
                        }
                        ForEach(workspace.signInSites) { site in
                            Button { picked = site } label: {
                                HStack(spacing: 12) {
                                    MikaSettingsIconTile(icon: .globe)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: site.host).scaledFont(size: 15.5).foregroundStyle(palette.ink)
                                        Text(subtitle(site)).scaledFont(size: 13).foregroundStyle(palette.hint)
                                    }
                                    Spacer(minLength: 8)
                                    Text(copy.text(.signInsManage)).scaledFont(size: 15).foregroundStyle(Color.accentColor)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 56)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(workspace.isClearingWebsiteData)
                            .accessibilityIdentifier("signIns.site." + site.host)
                            divider
                        }
                        Button { confirmAll = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "xmark").scaledFont(size: 14, weight: .semibold).foregroundStyle(palette.bad)
                                    .frame(width: 30, height: 30)
                                    .background(palette.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                                    .accessibilityHidden(true)
                                Text(copy.text(.signInsAllTitle)).scaledFont(size: 15.5).foregroundStyle(palette.bad)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16).frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workspace.isClearingWebsiteData)
                        .accessibilityIdentifier("signIns.signOutAll")
                    }
                }
                .padding(.top, 8)
                Text(copy.text(.signInsNote))
                    .scaledFont(size: 12).foregroundStyle(palette.hint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.top, 8)
                    .accessibilityIdentifier("signIns.note")
                if workspace.isClearingWebsiteData {
                    HStack {
                        BotPageProgress()
                        Text(localizer.text(.browserClearing)).foregroundStyle(palette.hint)
                    }
                    .padding(.top, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("signIns.clearing")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(copy.text(.webLogins))
        .navigationBarTitleDisplayMode(.inline)
        // Signing out reads WebKit's records first.
        .onAppear { workspace.refreshWebsiteRecords() }
        .onDisappear { clearFeedback.invalidate() }
        #if WOOWTECHBOT
        .botDialog(isPresented: picked != nil, dismiss: { picked = nil }) {
            if let site = picked {
                let clearing = site.isChallenged()
                BotDialogSurface {
                    BotDialogTitle(text: site.host)
                    BotDialogBody(text: detail(site))
                    // Android: 開啟登入 and 登出這個網站 (清除這個網站的資料 after a check or block) one above the other, then 取消.
                    VStack(spacing: 8) {
                        BotDialogButton(title: copy.text(.signInsOpenLogin), kind: .confirm, identifier: "signIns.openLogin") {
                            picked = nil
                            openSignIn(site)
                        }
                        BotDialogButton(title: clearing ? localizer.text(.sitesClearSite) : copy.text(.signInsSignOutSite), kind: .destructive,
                                        identifier: clearing ? "sites.clearSite" : "signIns.signOutSite") {
                            picked = nil
                            clearFeedback.start(notice: signedOutNotice(site, clearing: clearing)) { done in
                                workspace.signOut(site: site, completion: done)
                            }
                        }
                        BotDialogButton(title: copy.text(.cancel), identifier: "signIns.cancel") { picked = nil }
                    }
                    .padding(.top, 20)
                }
            }
        }
        .botDialog(isPresented: confirmAll, dismiss: { confirmAll = false }) {
            BotDialogSurface {
                BotDialogTitle(text: copy.text(.signInsAllQuestion))
                BotDialogBody(text: copy.text(.signInsAllBody))
                HStack(spacing: 8) {
                    BotDialogButton(title: copy.text(.cancel), identifier: "signIns.cancelSignOutAll") { confirmAll = false }
                    BotDialogButton(title: copy.text(.signInsAll), kind: .destructive, identifier: "signIns.confirmSignOutAll") {
                        confirmAll = false
                        clearFeedback.start(notice: copy.text(.signInsAllDone)) { done in
                            workspace.signOutAll(completion: done)
                        }
                    }
                }
                .padding(.top, 20)
            }
        }
        .botDialog(isPresented: clearFeedback.notice != nil, dismiss: { clearFeedback.notice = nil }) {
            BotDialogSurface {
                BotDialogBody(text: clearFeedback.notice ?? "").padding(.top, -16)
                HStack {
                    Spacer()
                    BotDialogButton(title: copy.text(.gotIt), kind: .confirm, identifier: "signIns.notice.done") { clearFeedback.notice = nil }
                        .frame(maxWidth: 160)
                }
                .padding(.top, 20)
            }
        }
        #else
        .confirmationDialog(picked?.host ?? "", isPresented: Binding(
            get: { picked != nil }, set: { if !$0 { picked = nil } }
        ), titleVisibility: .visible, presenting: picked) { site in
            Button(copy.text(.signInsOpenLogin)) {
                picked = nil
                openSignIn(site)
            }
            .accessibilityIdentifier("signIns.openLogin")
            let clearing = site.isChallenged()
            Button(clearing ? localizer.text(.sitesClearSite) : copy.text(.signInsSignOutSite), role: .destructive) {
                picked = nil
                clearFeedback.start(notice: signedOutNotice(site, clearing: clearing)) { done in
                    workspace.signOut(site: site, completion: done)
                }
            }
            .accessibilityIdentifier(clearing ? "sites.clearSite" : "signIns.signOutSite")
            Button(copy.text(.cancel), role: .cancel) { picked = nil }
        } message: { site in
            Text(detail(site))
        }
        .alert(copy.text(.signInsAllQuestion), isPresented: $confirmAll) {
            Button(copy.text(.signInsAll), role: .destructive) {
                clearFeedback.start(notice: copy.text(.signInsAllDone)) { done in
                    workspace.signOutAll(completion: done)
                }
            }
            .accessibilityIdentifier("signIns.confirmSignOutAll")
            Button(copy.text(.cancel), role: .cancel) {}
        } message: {
            Text(copy.text(.signInsAllBody))
        }
        .alert(clearFeedback.notice ?? "", isPresented: Binding(get: { clearFeedback.notice != nil }, set: { if !$0 { clearFeedback.notice = nil } })) {
            Button(copy.text(.gotIt)) { clearFeedback.notice = nil }.accessibilityIdentifier("signIns.notice.done")
        }
        #endif
    }

    private var divider: some View {
        Rectangle().fill(palette.hair).frame(height: 0.5).padding(.leading, 16).accessibilityHidden(true)
    }

    /// Play's row subtitle: 在渥屋助理裡登入過 · 碰到過驗證或攔截 · 最近造訪 11月14日 (date_pattern_md_compact),
    /// each part only when it applies.
    private func subtitle(_ site: BrowserSignInSite) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: copy.language.rawValue)
        formatter.dateFormat = copy.language == .english ? "MMM d" : "M月d日"
        var parts: [String] = []
        if site.signedIn { parts.append(copy.text(.signInsSignedInByYou)) }
        if site.isChallenged() { parts.append(localizer.text(.sitesChallenged)) }
        parts.append(copy.text(.signInsLastVisit, formatter.string(from: site.lastVisit)))
        return parts.joined(separator: " · ")
    }

    /// Play's dialog text: who signed in or visited, then the note after a check or block.
    private func detail(_ site: BrowserSignInSite) -> String {
        let base = site.signedIn ? copy.text(.signInsYouSignedIn) : localizer.text(.sitesAgentVisited)
        return site.isChallenged() ? base + "\n\n" + localizer.text(.sitesChallengedNote) : base
    }

    /// Play's web_cleared after a check or block, otherwise web_signed_out.
    private func signedOutNotice(_ site: BrowserSignInSite, clearing: Bool) -> String {
        clearing ? localizer.text(.sitesCleared(host: site.host)) : copy.text(.signInsSignedOut, site.host)
    }

    /// Play's 開啟登入: open the site in the browser to sign in again, for 給渥屋助理登入 (b14).
    private func openSignIn(_ site: BrowserSignInSite) {
        guard let url = URL(string: "https://" + site.host + "/") else { return }
        if let openSite {
            openSite(url)
        } else {
            dismiss()
            workspace.openSignIn(url)
        }
    }
}

/// Play's 記住的操作路線 page (RoutesScreen): one card row with how many routes
/// are saved and 全部清除, which asks once.
@MainActor
struct SavedRoutesView: View {
    @ObservedObject var store: LearningStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLocalizer) private var localizer
    @State private var confirmClear = false

    private var copy: MemoryDataCopy { MemoryDataCopy(language: localizer.language) }
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var count: Int { store.routes.routes.count }

    var body: some View {
        ScrollView {
            MikaSettingsCard {
                HStack(spacing: 12) {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                        .scaledFont(size: 14, weight: .medium).foregroundStyle(palette.ink)
                        .frame(width: 30, height: 30)
                        .background(palette.tile, in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(copy.text(.routesSaved)).scaledFont(size: 15.5).foregroundStyle(palette.ink)
                        Text(copy.text(count == 1 ? .routeCountDetailOne : .routeCountDetail, Int64(count))).scaledFont(size: 13).foregroundStyle(palette.hint)
                            .accessibilityIdentifier("routes.count")
                    }
                    Spacer(minLength: 8)
                    if count > 0 {
                        Button(copy.text(.routesClearAll)) { confirmClear = true }
                            .scaledFont(size: 15).foregroundStyle(palette.bad)
                            .buttonStyle(.plain)
                            .disabled(!store.available)
                            .accessibilityIdentifier("routes.clearAll")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 56)
            }
            .padding(.horizontal, 16).padding(.top, 8)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(copy.text(.routeTitle))
        .navigationBarTitleDisplayMode(.inline)
        #if WOOWTECHBOT
        .botDialog(isPresented: confirmClear, dismiss: { confirmClear = false }) {
            BotDialogSurface {
                BotDialogTitle(text: copy.text(.routesClearTitle))
                BotDialogBody(text: copy.text(.routesClearBody))
                HStack(spacing: 8) {
                    BotDialogButton(title: copy.text(.cancel), identifier: "routes.cancelClear") { confirmClear = false }
                    // Android: 清除 in ink, not red.
                    BotDialogButton(title: copy.text(.clear), kind: .confirm, identifier: "routes.confirmClear") {
                        confirmClear = false
                        store.mutateWeb { _, routes in routes.clear() }
                    }
                }
                .padding(.top, 20)
            }
        }
        #else
        .alert(copy.text(.routesClearTitle), isPresented: $confirmClear) {
            Button(copy.text(.clear), role: .destructive) {
                store.mutateWeb { _, routes in routes.clear() }
            }
            .accessibilityIdentifier("routes.confirmClear")
            Button(copy.text(.cancel), role: .cancel) {}
        } message: {
            Text(copy.text(.routesClearBody))
        }
        #endif
    }
}

/// A thin indeterminate bar while website data is being removed (the bot build's BotLinearProgress; the
/// system spinner in the store build).
private struct BotPageProgress: View {
    var body: some View {
        #if WOOWTECHBOT
        BotLinearProgress(fraction: nil)
        #else
        ProgressView()
        #endif
    }
}
