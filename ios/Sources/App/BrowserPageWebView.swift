#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// The browser's page (b6, Android PageFrame): it tells 問這一頁 when the
/// person's finger comes down on the page, and adds 問渥屋助理 to the text
/// selection menu. A task's own taps and typing are scripts inside the page and
/// never reach the view, so they are not taken for the person's.
@MainActor final class BrowserPageWebView: WKWebView {
    /// The person touched the page themselves.
    var onTouch: (() -> Void)?
    /// 問渥屋助理 in the selection menu, titled in the interface language; nil leaves the menu as it is.
    var askSelection: (title: String, action: () -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        addGestureRecognizer(PageTouchRecognizer { [weak self] in self?.onTouch?() })
    }

    required init?(coder: NSCoder) { nil }

    /// iOS builds the edit menu of the selected text from the responder chain.
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let ask = askSelection else { return }
        let item = UIAction(title: ask.title, identifier: UIAction.Identifier("io.woowtech.browser.askSelection")) { _ in ask.action() }
        let menu = UIMenu(title: "", options: .displayInline, children: [item])
        if builder.menu(for: .standardEdit) != nil { builder.insertSibling(menu, afterMenu: .standardEdit) }
        else { builder.insertChild(menu, atStartOfMenu: .root) }
    }

    /// The selected text, also inside a text field (never a password field), like Android UserBrowser.readSelection;
    /// nil when nothing is selected. Read in the app's own script world; nothing is sent anywhere.
    func readSelection() async -> String? {
        await withCheckedContinuation { continuation in
            evaluateJavaScript(Self.selectionScript, in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result, let text = value as? String,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continuation.resume(returning: nil); return }
                continuation.resume(returning: text)
            }
        }
    }

    static let selectionScript = """
    (function(){var s=window.getSelection();var t=s?String(s):'';var a=document.activeElement;
    if(!t&&a&&typeof a.selectionStart==='number'&&a.type!=='password')t=String(a.value||'').substring(a.selectionStart,a.selectionEnd);
    return t;})()
    """
}

/// Notices a finger coming down and then steps aside: it never recognizes, so
/// scrolling, taps and selection on the page work as before.
private final class PageTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let began: () -> Void

    init(began: @escaping () -> Void) {
        self.began = began
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        began()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}
#endif
