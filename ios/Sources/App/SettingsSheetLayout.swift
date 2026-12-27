import CoreGraphics

/// B1: the size of the settings sheet in Play 0.1.37-play.10 (e1606772). BotUiSettingsSheet.kt:66-80 and 125-128 with
/// Adaptive.kt:26-28 and 58: below 600 dp wide it is a bottom sheet from 12 dp under the status bar to the bottom, with a
/// handle and drag-down-to-close; from 600 dp it is a centred window 580 dp wide and min(86 % of the window, 760 dp)
/// tall, without the handle or the drag. Both have 16 dp corners. Kept free of SwiftUI so that
/// scripts/check_settings_sheet_layout.sh can check it on its own.
enum SettingsSheetLayout {
    /// Adaptive.SheetWindowMin: from this window width the sheet is a centred window.
    static let windowMinimumWidth: CGFloat = 600
    /// Adaptive.SheetWindow (Play measured it from the iPad's form sheet).
    static let windowWidth: CGFloat = 580
    static let windowMaximumHeight: CGFloat = 760
    static let windowHeightFraction: CGFloat = 0.86
    static let cornerRadius: CGFloat = 16

    /// A centred window, as Play's from 600 wide. Only an iPad can show one: an iPhone's sheet covers the width even when
    /// the phone lies sideways (a Pro Max is 932 wide then), so it stays the bottom sheet there (platform-diff.md, B1).
    static func showsWindow(windowWidth width: CGFloat, isPad: Bool) -> Bool {
        isPad && width >= windowMinimumWidth
    }

    /// The window's height for a window `height` tall; before the window has been measured, the most Play allows.
    static func windowHeight(forWindowHeight height: CGFloat) -> CGFloat {
        guard height > 0 else { return windowMaximumHeight }
        return min(height * windowHeightFraction, windowMaximumHeight)
    }
}
