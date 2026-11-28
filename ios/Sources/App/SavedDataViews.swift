import AssistantBrowser
import SwiftUI
import WebKit

/// Play's 網站登入 page (WebSitesSection): the sites you signed in to in the
/// built-in browser, signed-in ones first, each with its state and last visit;
/// open its sign-in, sign out of one, or sign out of all and clear web data.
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
    @State private var notice: String?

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
                                Text(copy.text(.signInsNone)).scaledFont(size: 15.5).foregroundStyle(palette.ink)
                                Text(copy.text(.signInsNoneDetail)).scaledFont(size: 13).foregroundStyle(palette.hint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("signIns.empty")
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
                    BotPageProgress().padding(.top, 12).accessibilityIdentifier("signIns.clearing")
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
        #if WOOWTECHBOT
        .botDialog(isPresented: picked != nil, dismiss: { picked = nil }) {
            if let site = picked {
                BotDialogSurface {
                    BotDialogTitle(text: site.host)
                    BotDialogBody(text: copy.text(site.signedIn ? .signInsYouSignedIn : .signInsWasSignedIn))
                    // Android: 開啟登入 and 登出這個網站 one above the other, then 取消.
                    VStack(spacing: 8) {
                        BotDialogButton(title: copy.text(.signInsOpenLogin), kind: .confirm, identifier: "signIns.openLogin") {
                            picked = nil
                            openSignIn(site)
                        }
                        BotDialogButton(title: copy.text(.signInsSignOutSite), kind: .destructive, identifier: "signIns.signOutSite") {
                            workspace.signOut(site: site)
                            picked = nil
                            notice = copy.text(.signInsSignedOut, site.host)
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
                        workspace.signOutAll()
                        notice = copy.text(.signInsAllDone)
                    }
                }
                .padding(.top, 20)
            }
        }
        .botDialog(isPresented: notice != nil, dismiss: { notice = nil }) {
            BotDialogSurface {
                BotDialogBody(text: notice ?? "").padding(.top, -16)
                HStack {
                    Spacer()
                    BotDialogButton(title: copy.text(.gotIt), kind: .confirm, identifier: "signIns.notice.done") { notice = nil }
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
            Button(copy.text(.signInsSignOutSite), role: .destructive) {
                workspace.signOut(site: site)
                notice = copy.text(.signInsSignedOut, site.host)
                picked = nil
            }
            .accessibilityIdentifier("signIns.signOutSite")
            Button(copy.text(.cancel), role: .cancel) { picked = nil }
        } message: { site in
            Text(copy.text(site.signedIn ? .signInsYouSignedIn : .signInsWasSignedIn))
        }
        .alert(copy.text(.signInsAllQuestion), isPresented: $confirmAll) {
            Button(copy.text(.signInsAll), role: .destructive) {
                workspace.signOutAll()
                notice = copy.text(.signInsAllDone)
            }
            .accessibilityIdentifier("signIns.confirmSignOutAll")
            Button(copy.text(.cancel), role: .cancel) {}
        } message: {
            Text(copy.text(.signInsAllBody))
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button(copy.text(.gotIt)) { notice = nil }.accessibilityIdentifier("signIns.notice.done")
        }
        #endif
    }

    private var divider: some View {
        Rectangle().fill(palette.hair).frame(height: 0.5).padding(.leading, 16).accessibilityHidden(true)
    }

    /// Play's row subtitle: 在渥屋助理裡登入過 · 最近造訪 11月14日 (date_pattern_md_compact).
    private func subtitle(_ site: BrowserSignInSite) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: copy.language.rawValue)
        formatter.dateFormat = copy.language == .english ? "MMM d" : "M月d日"
        let state = copy.text(site.signedIn ? .signInsSignedInByYou : .signInsLooksSignedOut)
        return state + " · " + copy.text(.signInsLastVisit, formatter.string(from: site.lastVisit))
    }

    /// Play's 開啟登入: open the site in the browser to sign in again.
    private func openSignIn(_ site: BrowserSignInSite) {
        guard let url = URL(string: "https://" + site.host + "/") else { return }
        if let openSite {
            openSite(url)
        } else {
            dismiss()
            workspace.open(url)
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
                        Text(copy.text(.routeCountDetail, Int64(count))).scaledFont(size: 13).foregroundStyle(palette.hint)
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
