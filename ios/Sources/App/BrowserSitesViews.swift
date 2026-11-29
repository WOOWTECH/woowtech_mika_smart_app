#if WOOWTECHBOT
import SwiftUI
import UIKit

/// Android's LoginBanner (BrowserPageParts.kt, b14): under the address bar while the page is open
/// for 給渥屋助理登入 and its site is not signed in yet. 登入好了 checks the page
/// (BrowserWorkspace.confirmSignIn). The page loads the version web tasks get, WebKit's
/// recommended one: the phone version on iPhone, the desktop version on iPad.
@MainActor
struct BrowserSignInBanner: View {
    @ObservedObject var workspace: BrowserWorkspace
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        let version = localizer.text(BotBrand.isTablet ? .browserChromeDesktop : .browserChromeMobile)
        HStack(spacing: 10) {
            (Text(localizer.text(.sitesLoginForAgent)).fontWeight(.semibold)
                + Text(localizer.text(.sitesLoginForAgentSub(version: version))))
                .scaledFont(size: 13).foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            // The look spec's small primary .ui-button (3.3): 28 high, ink with the page colour.
            Button { workspace.confirmSignIn() } label: {
                Text(localizer.text(.sitesLoginDone)).scaledFont(size: 13, weight: .medium).lineLimit(1)
                    .foregroundStyle(palette.background)
                    .padding(.horizontal, 12).frame(minHeight: 28)
                    .background(palette.ink, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sites.banner.done")
        }
        .padding(.horizontal, 12).padding(.vertical, 2)
        // Android's accentSoft on the woowtechbot palette (#E4E4E4 / #2C2C2E), the glass tone here.
        .background(palette.glass, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sites.banner")
    }
}

/// b14's notices (Play's toast): 已登入… back on the start page, or 頁面上看著還沒登入… on the page.
@MainActor
struct BrowserSiteNoticeToast: View {
    @ObservedObject var workspace: BrowserWorkspace
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = BrowserPalette(colorScheme)
        ZStack {
            if let notice = workspace.siteNotice {
                Text(verbatim: localizer.text(notice.text))
                    .font(.subheadline).foregroundStyle(palette.background)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(palette.primary.opacity(0.9), in: Capsule())
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                    .accessibilityIdentifier("sites.notice")
            }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: workspace.siteNotice)
        .onChange(of: workspace.siteNotice) { _, notice in
            guard let notice else { return }
            UIAccessibility.post(notification: .announcement, argument: localizer.text(notice.text))
        }
    }
}
#endif
