import AssistantBrowser
import SwiftUI

/// Android BrowserStartContent below the search field: 用<引擎>搜尋, 常用網站 (整理 when there are any; long-press
/// also edits), 最近開啟 (at most 10, Android's time words, 清除 at once), and while typing Android's suggestions:
/// 搜尋「…」 or the address, then up to five recent pages. Only the data this iOS browser stores is shown.
@MainActor
struct BrowserStartPageView: View {
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var workspace: BrowserWorkspace
    let query: String
    let onSubmit: () -> Void
    let onOpen: (URL) -> Void
    /// A tile of 常用網站 in the bot build (b13), which may open for 給渥屋助理登入 (b14).
    var onOpenSite: (BrowserFrequentSite) -> Void = { _ in }
    @State private var editing = false
    @State private var toast: String?
    @State private var toastID = UUID()
    @State private var jiggle = false

    /// Android RecentPages.LIMIT and StartPageModel.MAX_RECENT_SUGGESTIONS.
    static let recentLimit = 10
    static let suggestionLimit = 5

    private var palette: BrowserPalette { BrowserPalette(colorScheme) }
    #if WOOWTECHBOT
    /// b13: bookmarks and the sites web tasks visited or you signed in to (Play's BrowserFavorites.combine).
    private var frequentSites: [BrowserFrequentSite] { workspace.library.frequentSites }
    private var hasFavorites: Bool { !frequentSites.isEmpty }
    #else
    private var hasFavorites: Bool { !workspace.library.bookmarks.isEmpty }
    #endif
    private var cleanQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var engineName: String { workspace.searchSettings.selected.name }
    private var matchingHistory: [BrowserSavedPage] {
        let target = BrowserAddressInput.resolve(cleanQuery, settings: workspace.searchSettings)
        return Array(workspace.library.history.lazy.filter {
            ($0.title.localizedCaseInsensitiveContains(cleanQuery) || $0.url.absoluteString.localizedCaseInsensitiveContains(cleanQuery))
                && $0.url != target
        }.prefix(Self.suggestionLimit))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if editing {
                    // Android: the bar reads 整理常用網站 with 完成; only the grid and two hints show.
                    HStack {
                        Text(localizer.text(.browserEditFavorites)).font(.headline).foregroundStyle(palette.primary)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button(localizer.text(.browserStartDone)) { editing = false }
                            .font(.body.weight(.semibold))
                            .accessibilityIdentifier("browser.favorites.done")
                    }
                    .padding(.top, 14)
                    sectionHeader(localizer.text(.browserTapX), action: nil, actionID: "") {}
                    favorites
                    Text(localizer.text(.browserLongPress))
                        .font(.caption).foregroundStyle(palette.tertiary)
                        .frame(maxWidth: .infinity).padding(.top, 14)
                } else if cleanQuery.isEmpty {
                    sectionHeader(localizer.text(.browserBookmarks),
                                  action: hasFavorites ? localizer.text(.browserStartEdit) : nil,
                                  actionID: "browser.favorites.edit") {
                        editing = true
                    }
                    favorites
                    #if WOOWTECHBOT
                    if frequentSites.contains(where: \.signedIn) { signedInLegend }
                    #endif
                    sectionHeader(localizer.text(.browserStartRecent),
                                  action: workspace.library.history.isEmpty ? nil : localizer.text(.browserStartClear),
                                  actionID: "browser.start.history.clear") {
                        // Android clears at once (Q6).
                        workspace.clearHistory()
                    }
                    recent
                } else {
                    suggestions
                    Text(localizer.text(.browserTypingNote(name: engineName)))
                        .font(.caption).foregroundStyle(palette.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(.top, 10)
                        .accessibilityIdentifier("browser.start.typingNote")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.background)
        .accessibilityIdentifier("browser.start")
        .overlay(alignment: .bottom) {
            if let toast {
                Text(verbatim: toast)
                    .font(.subheadline).foregroundStyle(palette.background)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(palette.primary.opacity(0.9), in: Capsule())
                    .padding(.bottom, 24).padding(.horizontal, 24)
                    .transition(.opacity)
                    .accessibilityIdentifier("browser.toast")
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: toast)
        .onChange(of: editing) { _, editing in
            jiggle = false
            if editing && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.12).repeatForever(autoreverses: true)) { jiggle = true }
            }
        }
        .onChange(of: hasFavorites) { _, has in if !has { editing = false } }
    }

    /// Android's short notice at the bottom (a toast), gone after two seconds.
    private func show(_ text: String) {
        let id = UUID()
        toastID = id; toast = text
        UIAccessibility.post(notification: .announcement, argument: text)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastID == id { toast = nil }
        }
    }

    private func sectionHeader(_ title: String, action: String?, actionID: String,
                               perform: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.secondary)
            Spacer()
            if let action {
                Button(action, action: perform)
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier(actionID)
            }
        }
        .padding(.top, 18).padding(.bottom, 10)
    }

    private var favorites: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 14) {
            #if WOOWTECHBOT
            ForEach(Array(frequentSites.enumerated()), id: \.element.id) { index, site in
                siteCell(site, index: index)
            }
            #else
            ForEach(Array(workspace.library.bookmarks.enumerated()), id: \.element.id) { index, page in
                let name = page.url.host.map { workspace.siteFace($0).name } ?? localizer.stored(page.title)
                ZStack(alignment: .topLeading) {
                    Button {
                        if !editing { onOpen(page.url) }
                    } label: {
                        VStack(spacing: 7) {
                            siteTile(page.url.host ?? "", size: 54)
                            Text(verbatim: name).font(.caption).foregroundStyle(palette.secondary)
                                .lineLimit(1).frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.plain)
                    // Android: a long press on a site opens the editing mode too.
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in if !editing { editing = true } })
                    .accessibilityIdentifier("browser.favorite.open.\(page.id)")
                    if editing {
                        Button(role: .destructive) {
                            workspace.removeBookmark(page.id)
                            show(localizer.text(.browserRemoved(name: name)))
                        } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold))
                                .foregroundStyle(palette.background)
                                .frame(width: 22, height: 22).background(palette.secondary, in: Circle())
                        }
                        .accessibilityLabel(localizer.text(.browserStartRemoveBookmark(name: name)))
                        .accessibilityIdentifier("browser.favorite.remove.\(page.id)")
                        .offset(x: -5, y: -5)
                    }
                }
                .rotationEffect(.degrees(editing && jiggle ? (index.isMultiple(of: 2) ? 2 : -2) : 0))
            }
            #endif
            if !editing {
                Button { show(localizer.text(.browserStartAddBookmarkHelp)) } label: {
                    VStack(spacing: 7) {
                        Image(systemName: "plus").font(.title3)
                            .frame(width: 54, height: 54)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.edge, lineWidth: 0.5))
                        Text(localizer.text(.browserStartAdd)).font(.caption).foregroundStyle(palette.secondary)
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localizer.text(.browserStartAddBookmark))
                .accessibilityIdentifier("browser.favorites.add")
            }
        }
        .accessibilityIdentifier("browser.favorites")
    }

    #if WOOWTECHBOT
    /// Play's SiteCell: the tile and name of the website (SiteLooks: the name its pages gave, or the
    /// registrable domain without its suffix); a bookmark keeps its page and identifiers. Signed in, the
    /// tile carries Play's green dot at its bottom right.
    private func siteCell(_ site: BrowserFrequentSite, index: Int) -> some View {
        let name = workspace.siteFace(site.host).name
        let openID = site.bookmark.map { "browser.favorite.open.\($0.id)" } ?? "sites.favorite.open.\(site.site)"
        let removeID = site.bookmark.map { "browser.favorite.remove.\($0.id)" } ?? "sites.favorite.remove.\(site.site)"
        return ZStack(alignment: .topLeading) {
            Button {
                if !editing { onOpenSite(site) }
            } label: {
                VStack(spacing: 7) {
                    siteTile(site.host, size: 54)
                        .overlay(alignment: .bottomTrailing) { if site.signedIn { signedInDot(size: 15).offset(x: 3, y: 3) } }
                    Text(verbatim: name).font(.caption).foregroundStyle(palette.secondary)
                        .lineLimit(1).frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.plain)
            // Android: a long press on a site opens the editing mode too.
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in if !editing { editing = true } })
            .accessibilityLabel(name)
            .accessibilityValue(site.signedIn ? localizer.text(.sitesLoginLegend) : "")
            .accessibilityIdentifier(openID)
            if editing {
                Button(role: .destructive) {
                    workspace.removeFrequentSite(site)
                    show(localizer.text(.browserRemoved(name: name)))
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold))
                        .foregroundStyle(palette.background)
                        .frame(width: 22, height: 22).background(palette.secondary, in: Circle())
                }
                .accessibilityLabel(localizer.text(.browserStartRemoveBookmark(name: name)))
                .accessibilityIdentifier(removeID)
                .offset(x: -5, y: -5)
            }
        }
        .rotationEffect(.degrees(editing && jiggle ? (index.isMultiple(of: 2) ? 2 : -2) : 0))
    }

    /// Play's dot: the ok colour inside a ring of the page colour.
    private func signedInDot(size: CGFloat) -> some View {
        Circle().fill(MikaVisualPalette(colorScheme).ok)
            .padding(size > 10 ? 2.5 : 0)
            .background(palette.background, in: Circle())
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// Play's BROWSER_LOGIN_LEGEND under the grid while a tile is signed in.
    private var signedInLegend: some View {
        HStack(spacing: 6) {
            signedInDot(size: 9)
            Text(localizer.text(.sitesLoginLegend)).scaledFont(size: 12).foregroundStyle(palette.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sites.legend")
    }
    #endif

    // Keep identifiers on the content rows: iOS 26 exposes the empty Text as
    // this container's element when a container identifier is set here.
    private var recent: some View {
        let pages = Array(workspace.library.history.prefix(Self.recentLimit))
        return VStack(spacing: 0) {
            if pages.isEmpty {
                Text(localizer.text(.browserNoHistory))
                    .font(.subheadline).foregroundStyle(palette.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .accessibilityIdentifier("browser.start.history.empty")
            }
            ForEach(pages) { page in
                if page.id != pages.first?.id { Divider().padding(.leading, 56) }
                historyRow(page, subtitle: nil)
            }
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.edge, lineWidth: 0.5))
    }

    /// Android StartPageModel.suggestions: 搜尋「…」 (the engine under it) or the address itself (開啟網址), then up
    /// to five recent pages whose title or address has the words (最近開啟).
    private var suggestions: some View {
        let target = BrowserAddressInput.resolve(cleanQuery, settings: workspace.searchSettings)
        let isSearch = target.map { workspace.searchSettings.match($0) != nil } ?? true
        return VStack(spacing: 0) {
            Button(action: onSubmit) {
                HStack(spacing: 12) {
                    // Play's SuggestionCard: the search mark, the address's site tile, or a globe without a host.
                    if !isSearch, let host = target?.host, !host.isEmpty {
                        siteTile(host, size: 28)
                    } else {
                        Image(systemName: isSearch ? "magnifyingglass" : "globe").font(.caption)
                            .frame(width: 28, height: 28).background(palette.neutral, in: RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isSearch ? localizer.text(.browserSearchQuoted(query: cleanQuery)) : cleanQuery)
                            .lineLimit(1).foregroundStyle(palette.primary)
                        Text(isSearch ? engineName : localizer.text(.browserOpenURL))
                            .font(.caption).foregroundStyle(palette.tertiary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16).frame(minHeight: 56)
                // A plain button takes taps only on what it draws; the whole row
                // counts, including the gap the Spacer leaves on a wide iPad row.
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("browser.suggestion.submit")
            ForEach(matchingHistory) { page in
                Divider().padding(.leading, 56)
                historyRow(page, subtitle: localizer.text(.browserStartRecent))
            }
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.edge, lineWidth: 0.5))
        .padding(.top, 10)
        .accessibilityIdentifier("browser.suggestions")
    }

    private func historyRow(_ page: BrowserSavedPage, subtitle: String?) -> some View {
        Button { onOpen(page.url) } label: {
            HStack(spacing: 12) {
                if workspace.searchSettings.match(page.url) != nil {
                    Image(systemName: "magnifyingglass").font(.caption)
                        .frame(width: 28, height: 28).background(palette.neutral, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    siteTile(page.url.host ?? "", size: 28)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let match = workspace.searchSettings.match(page.url) {
                        Text(localizer.text(.browserHistorySearch(query: match.query))).lineLimit(1)
                        Text(subtitle ?? match.engineName).font(.caption).foregroundStyle(palette.tertiary)
                    } else {
                        // Play's recentRows: the page's title, or the site's name without one, over the site's name.
                        let site = workspace.siteName(page.url)
                        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        Text(verbatim: title.isEmpty || title == page.url.host ? site : localizer.stored(page.title)).lineLimit(1)
                        Text(verbatim: subtitle ?? site).font(.caption).foregroundStyle(palette.tertiary).lineLimit(1)
                    }
                }
                .foregroundStyle(palette.primary)
                Spacer(minLength: 4)
                if subtitle == nil {
                    Text(Self.relativeTime(page.date, localizer: localizer))
                        .font(.system(size: 12)).foregroundStyle(palette.tertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 56)
            // On iPad (run 43606357170) a tap in the middle of the row fell in the
            // Spacer's gap and opened nothing; the whole row counts.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("browser.start.history.open.\(page.id)")
    }

    /// Android StartPageModel.relativeTime: 剛剛, N 分鐘前, 今天 11:20, 昨天, 10 月 21 日 (with the year when not this year).
    static func relativeTime(_ date: Date, now: Date = .now, localizer: AppLocalizer) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds >= 0 && seconds < 60 { return localizer.text(.browserJustNow) }
        if seconds >= 60 && seconds < 3600 { return localizer.text(.browserMinutesAgo(count: Int(seconds / 60))) }
        let calendar = Calendar(identifier: .gregorian)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: localizer.language == .english ? "en_US_POSIX" : "zh_Hant_TW")
        if days == 0 {
            formatter.dateFormat = "HH:mm"
            return localizer.text(.browserTodayAt(time: formatter.string(from: date)))
        }
        if days == 1 { return localizer.text(.browserYesterday) }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let monthDay = localizer.language == .english ? "MMM d" : "M 月 d 日"
        let yearMonthDay = localizer.language == .english ? "MMM d, yyyy" : "yyyy 年 M 月 d 日"
        formatter.dateFormat = sameYear ? monthDay : yearMonthDay
        return formatter.string(from: date)
    }

    /// Play's SiteTile with the host's face (SiteLooks): its icon, or its colour and first character.
    private func siteTile(_ host: String, size: CGFloat) -> some View {
        BrowserSiteTile(face: workspace.siteFace(host), size: size)
    }
}

struct BrowserPalette {
    let background: Color
    let surface: Color
    let neutral: Color
    let primary: Color
    let secondary: Color
    let tertiary: Color
    let edge: Color

    #if WOOWTECHBOT
    /// Android's Direct theme paints this page from the same tokens as the rest of the app.
    init(_ scheme: ColorScheme) {
        let direct = MikaVisualPalette(scheme)
        background = direct.background; surface = direct.surface
        neutral = direct.ink.opacity(scheme == .dark ? 0.07 : 0.05)
        primary = direct.ink; secondary = direct.secondaryInk; tertiary = direct.hintInk
        edge = direct.edge
    }
    #else
    init(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        background = dark ? Color(red: 14.0/255, green: 14.0/255, blue: 16.0/255)
                          : Color(red: 247.0/255, green: 247.0/255, blue: 248.0/255)
        surface = dark ? Color(red: 26.0/255, green: 26.0/255, blue: 29.0/255) : .white
        neutral = dark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
        primary = dark ? Color(red: 242.0/255, green: 242.0/255, blue: 244.0/255)
                       : Color(red: 28.0/255, green: 28.0/255, blue: 30.0/255)
        secondary = dark ? Color(red: 164.0/255, green: 165.0/255, blue: 173.0/255)
                         : Color(red: 95.0/255, green: 96.0/255, blue: 104.0/255)
        tertiary = dark ? Color(red: 108.0/255, green: 109.0/255, blue: 117.0/255)
                        : Color(red: 154.0/255, green: 155.0/255, blue: 163.0/255)
        edge = dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)
    }
    #endif
}
