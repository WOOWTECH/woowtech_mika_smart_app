import XCTest
@testable import WoowAssistant

@MainActor final class BrowserChromeLocalizationIntegrationTests: XCTestCase {
    func testPackagedStartAndChromeStringsHaveBothLanguages() {
        let messages: [AppText] = [
            .browserStartDone, .browserStartEdit, .browserStartRecent, .browserStartClear,
            .browserStartAddBookmark,
            .browserStartOK, .browserStartAddBookmarkHelp, .browserStartRemoveBookmark(name: "Page"),
            .browserStartAdd, .browserStartSuggestionSubtitle,
            .browserChromeClosePage, .browserChromeAddressPlaceholder, .browserChromeEditAddress,
            .browserChromeClearInput,
            .browserChromeStop, .browserChromeReload, .browserChromeOpen,
            .browserChromeSearchEngine(name: "Engine"),
            .browserChromeReturnManual, .browserChromeResearch,
            .browserChromeResearchSite, .browserPageAskResearch, .browserChromeInteract,
            .browserChromeCurrentDesktop,
            .browserChromeCurrentMobile, .browserChromeMobileWebsite, .browserChromeDesktopWebsite,
            .browserChromeSiteModeHelp, .browserChromeSiteMode, .browserChromeDesktop,
            .browserChromeMobile,
            .browserChromeBack, .browserChromeForward, .browserChromeHome, .browserChromeShare,
            .browserChromeShareUnavailable, .browserChromeMore, .browserChromeWebsite,
            .browserChromeCopyLink, .browserChromeOpenOutside,
            .browserChromeRemoveBookmark, .browserChromeAddBookmark,
            .browserChromeSwitchMobile, .browserChromeSwitchDesktop, .browserChromeDone,
            // Play's 更多 rows' second line and its toasts (platform-diff.md F1).
            .browserKeepDesktop, .browserKeepMobile, .browserSwitchedDesktop, .browserSwitchedMobile,
            .browserFavorited, .browserUnfavorited, .browserLinkCopied
        ]
        // The library sheet (bookmark list) and find in page were removed like the
        // Play build, so their three strings are no longer shown or listed here.
        // The address pill shows a results page's search words, as Play's page bar
        // does, in place of the separate 搜尋：…（…） line. Like Play, the screen
        // has no explanation paragraph or automation notice. The start page's
        // suggestion help went with Android woow.27's start page (ccd80fd2), and
        // 3ecb024b took it off this list.
        XCTAssertEqual(messages.count, 52)
        for language in AppDisplayLanguage.allCases {
            let localizer = AppLocalizer(language: language)
            for message in messages {
                let resolved = localizer.resolve(message)
                XCTAssertEqual(resolved.language, language, message.key)
                XCTAssertFalse(resolved.usedFallback, message.key)
                XCTAssertFalse(resolved.text.isEmpty, message.key)
                XCTAssertTrue(message.key.hasPrefix("browser."), message.key)
            }
        }
    }

    func testLocalizedControlsPreserveStableMeaningAndUntrustedNames() {
        let hant = AppLocalizer(language: .traditionalChinese)
        // A Simplified Chinese system shows the Traditional Chinese words.
        let simplifiedSystem = AppLocalizer(language: AppLanguage.system.resolve(preferredLanguages: ["zh-Hans-CN"]))
        let english = AppLocalizer(language: .english)
        XCTAssertEqual(hant.text(.browserStartRecent), "最近開啟")
        XCTAssertEqual(simplifiedSystem.text(.browserStartRecent), "最近開啟")
        XCTAssertEqual(english.text(.browserStartRecent), "Recently opened")
        XCTAssertEqual(hant.text(.browserChromeHome), "起始頁")
        XCTAssertEqual(simplifiedSystem.text(.browserChromeHome), "起始頁")
        XCTAssertEqual(english.text(.browserChromeHome), "Start page")
        XCTAssertEqual(hant.text(.browserPageAskResearch), "問渥屋助理研究此網站")
        XCTAssertEqual(simplifiedSystem.text(.browserPageAskResearch), "問渥屋助理研究此網站")
        XCTAssertEqual(english.text(.browserPageAskResearch), "Ask woowtech agent to research this site")
        // Play browser_open_outside: the page goes to the system browser.
        XCTAssertEqual(hant.text(.browserChromeOpenOutside), "在其他瀏覽器裡開啟")
        XCTAssertEqual(simplifiedSystem.text(.browserChromeOpenOutside), "在其他瀏覽器裡開啟")
        XCTAssertEqual(english.text(.browserChromeOpenOutside), "Open in another browser")

        let page = "%n browser.start.recent 🧋"
        let query = "%1$@ browser.chrome.search.match"
        let engine = "%s 🧭"
        for language in AppDisplayLanguage.allCases {
            let localizer = AppLocalizer(language: language)
            let remove = localizer.text(.browserStartRemoveBookmark(name: page))
            XCTAssertEqual(remove.components(separatedBy: page).count, 2)
            let search = localizer.text(.browserChromeSearchMatch(query: query, engine: engine))
            XCTAssertEqual(search.components(separatedBy: query).count, 2)
            XCTAssertEqual(search.components(separatedBy: engine).count, 2)
        }
    }
}
