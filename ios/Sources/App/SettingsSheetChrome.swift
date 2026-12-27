#if os(iOS)
import SwiftUI

/// B1 (Play SettingsSheetHeader, SettingsLook.kt:115-170): every page in the settings sheet has ✕ at its trailing end,
/// which closes the whole sheet, named 關閉設定. The sheet hands its close down the navigation stack; a settings page
/// shown anywhere else (the bot panel's model page has its own close) finds none and shows no ✕.
struct SettingsSheetClose {
    let label: String
    let action: () -> Void
}

private struct SettingsSheetCloseKey: EnvironmentKey {
    static let defaultValue: SettingsSheetClose? = nil
}

extension EnvironmentValues {
    var settingsSheetClose: SettingsSheetClose? {
        get { self[SettingsSheetCloseKey.self] }
        set { self[SettingsSheetCloseKey.self] = newValue }
    }
}

private struct SettingsSheetCloseItem: ViewModifier {
    @Environment(\.settingsSheetClose) private var close

    func body(content: Content) -> some View {
        content.toolbar {
            if let close {
                ToolbarItem(placement: .topBarTrailing) {
                    // Play: a 32 dp circle with a 16 dp cross in the secondary ink; 44 pt here, iOS's smallest target.
                    Button(action: close.action) {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .regular)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(close.label)
                    .accessibilityIdentifier("settings.sheet.close")
                }
            }
        }
    }
}

private struct SettingsSheetPresentation: ViewModifier {
    let window: Bool
    let windowHeight: CGFloat

    func body(content: Content) -> some View {
        sized(content)
            // Play's phone sheet reaches from just under the status bar to the bottom: the large detent.
            .presentationDetents([.large])
            .presentationDragIndicator(window ? .hidden : .visible)
            .presentationCornerRadius(SettingsSheetLayout.cornerRadius)
    }

    /// Play's centred window: 580 wide and min(86 %, 760) tall. iOS 17 has no way to size a sheet, so there the iPad's
    /// own form sheet (also 580 wide) is used.
    @ViewBuilder private func sized(_ content: Content) -> some View {
        if window {
            if #available(iOS 18.0, *) {
                content
                    .frame(width: SettingsSheetLayout.windowWidth,
                           height: SettingsSheetLayout.windowHeight(forWindowHeight: windowHeight))
                    .presentationSizing(.fitted)
            } else {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    /// ✕ on a page of the settings sheet; nothing elsewhere.
    func settingsSheetCloseItem() -> some View { modifier(SettingsSheetCloseItem()) }

    /// The settings sheet's shape: a bottom sheet with a handle, or (`window`) Play's centred window.
    func settingsSheetPresentation(window: Bool, windowHeight: CGFloat) -> some View {
        modifier(SettingsSheetPresentation(window: window, windowHeight: windowHeight))
    }
}
#endif
