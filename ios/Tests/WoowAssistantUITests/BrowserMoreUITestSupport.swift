import XCTest

/// The browser's half-height SwiftUI presentation is not exposed as an AX
/// Sheet on every iOS release. Its Done button and List are visible controls.
func revealBrowserMoreItem(_ item: XCUIElement, in app: XCUIApplication) -> Bool {
    guard app.buttons["browser.more.close"].waitForExistence(timeout: 10) else { return false }
    func visible() -> Bool {
        guard item.exists, item.isEnabled, item.isHittable else { return false }
        let frame = item.frame
        return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.contains(frame)
    }
    if visible() { return true }
    let lists = app.collectionViews.allElementsBoundByAccessibilityElement + app.tables.allElementsBoundByAccessibilityElement
    guard let list = lists.first(where: { $0.exists && $0.isHittable }) else { return false }
    for _ in 0..<4 {
        list.swipeUp()
        if visible() { return true }
    }
    return false
}
