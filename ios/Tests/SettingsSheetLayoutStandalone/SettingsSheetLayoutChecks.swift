/// B1: the settings sheet's size against Play 0.1.37-play.10 (BotUiSettingsSheet.kt:66-80, 125-128; Adaptive.kt:26-28, 58).
/// Run with scripts/check_settings_sheet_layout.sh (compiles Sources/App/SettingsSheetLayout.swift with this file).
import Foundation

@main
struct SettingsSheetLayoutChecks {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        if ok { print("ok   \(what)") } else { failures += 1; print("FAIL \(what)") }
    }

    static func main() {
        // Play's numbers.
        check(SettingsSheetLayout.windowMinimumWidth == 600, "the window starts at 600 wide (Adaptive.SheetWindowMin)")
        check(SettingsSheetLayout.windowWidth == 580, "the window is 580 wide (Adaptive.SheetWindow)")
        check(SettingsSheetLayout.cornerRadius == 16, "16 corners on both shapes")

        // Bottom sheet below 600, window from 600, on an iPad only.
        check(!SettingsSheetLayout.showsWindow(windowWidth: 599.5, isPad: true), "599.5 wide iPad: bottom sheet")
        check(SettingsSheetLayout.showsWindow(windowWidth: 600, isPad: true), "600 wide iPad: window")
        check(SettingsSheetLayout.showsWindow(windowWidth: 1024, isPad: true), "iPad landscape: window")
        check(SettingsSheetLayout.showsWindow(windowWidth: 744, isPad: true), "iPad mini upright: window")
        check(!SettingsSheetLayout.showsWindow(windowWidth: 320, isPad: true), "iPad Slide Over: bottom sheet")
        check(!SettingsSheetLayout.showsWindow(windowWidth: 393, isPad: false), "iPhone upright: bottom sheet")
        check(!SettingsSheetLayout.showsWindow(windowWidth: 932, isPad: false), "iPhone sideways (iOS cannot centre a sheet there): bottom sheet")

        // min(86 % of the window, 760).
        check(SettingsSheetLayout.windowHeight(forWindowHeight: 1366) == 760, "13-inch iPad upright: 760")
        check(SettingsSheetLayout.windowHeight(forWindowHeight: 1024) == 760, "11-inch iPad upright: 760")
        check(abs(SettingsSheetLayout.windowHeight(forWindowHeight: 744) - 639.84) < 0.001, "iPad landscape 744 tall: 86 %")
        check(abs(SettingsSheetLayout.windowHeight(forWindowHeight: 800) - 688) < 0.001, "800 tall: 688")
        check(SettingsSheetLayout.windowHeight(forWindowHeight: 0) == 760, "not measured yet: the most Play allows, never 0")
        check(SettingsSheetLayout.windowHeight(forWindowHeight: -1) == 760, "a negative height is treated as not measured")

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        if failures != 0 { exit(1) }
    }
}
