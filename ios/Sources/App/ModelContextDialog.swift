#if WOOWTECHBOT
import AssistantModels
import SwiftUI

/// b10 上下文與壓縮 (Android ModelSetupScreen ModelContextControl): one provider's model,
/// shared by every role that uses it. Blank fields are automatic; a typed trigger must be
/// in the range the window allows, or 儲存 stays off. 重置 empties both fields.
struct ModelContextDialog: View {
    let model: String
    /// The window the model is taken to have without a saved one.
    let modelWindow: Int
    let localizer: AppLocalizer
    /// False when the settings could not be written.
    let save: (ModelContextSettings) -> Bool
    let close: () -> Void
    @State private var window: String
    @State private var trigger: String
    @State private var saveFailed = false
    @Environment(\.colorScheme) private var scheme

    init(model: String, modelWindow: Int, saved: ModelContextSettings, localizer: AppLocalizer,
         save: @escaping (ModelContextSettings) -> Bool, close: @escaping () -> Void) {
        self.model = model; self.modelWindow = modelWindow; self.localizer = localizer
        self.save = save; self.close = close
        _window = State(initialValue: saved.windowTokens.map(String.init) ?? "")
        _trigger = State(initialValue: saved.triggerTokens.map(String.init) ?? "")
    }

    /// Android positiveInt: digits only, above zero.
    static func positive(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(text), value > 0 else { return nil }
        return value
    }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        let settings = ModelContextSettings(windowTokens: Self.positive(window), triggerTokens: Self.positive(trigger))
        let limits = settings.limits(modelWindow: modelWindow)
        let blankWindow = window.trimmingCharacters(in: .whitespaces).isEmpty
        let blankTrigger = trigger.trimmingCharacters(in: .whitespaces).isEmpty
        let badWindow = !blankWindow && settings.windowTokens == nil
        let badTrigger = !blankTrigger && (settings.triggerTokens == nil || (!badWindow && settings.triggerTokens != limits.trigger))
        BotDialogSurface {
            BotDialogTitle(text: localizer.text(.modelContextTitle))
            Text(verbatim: model).scaledFont(size: 14.5, design: .monospaced).foregroundStyle(palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
            BotDialogBody(text: localizer.text(.modelContextNote))
            ModelContextField(label: localizer.text(.modelContextWindow), text: $window,
                              placeholder: localizer.text(.modelContextAuto(tokens: modelWindow)),
                              invalid: badWindow, identifier: "roles.context.window") { saveFailed = false }
                .padding(.top, 16)
            if badWindow { note(localizer.text(.modelContextInteger), color: palette.destructive) }
            ModelContextField(label: localizer.text(.modelContextTrigger), text: $trigger,
                              placeholder: localizer.text(.modelContextAuto(tokens: limits.trigger)),
                              invalid: badTrigger, identifier: "roles.context.trigger") { saveFailed = false }
                .padding(.top, 12)
            if !badWindow && limits.usable > 0 {
                note(localizer.text(.modelContextRange(low: max(limits.minTrigger, 1), high: limits.usable)),
                     color: badTrigger ? palette.destructive : palette.secondaryInk)
                    .accessibilityIdentifier("roles.context.range")
            } else if badTrigger {
                note(localizer.text(.modelContextInteger), color: palette.destructive)
            }
            if !badWindow && (blankTrigger || settings.triggerTokens != nil) {
                note(localizer.text(.modelContextEffective(window: limits.window, trigger: limits.trigger)), color: palette.ink)
                    .padding(.top, 4)
                    .accessibilityIdentifier("roles.context.effective")
            }
            Button(localizer.text(.commonReset)) { window = ""; trigger = ""; saveFailed = false }
                .scaledFont(size: 14, weight: .medium).foregroundStyle(palette.accent)
                .frame(minHeight: 44).padding(.top, 4)
                .accessibilityIdentifier("roles.context.reset")
            if saveFailed {
                note(localizer.text(.modelContextSaveFailed), color: palette.destructive)
                    .accessibilityIdentifier("roles.context.saveFailed")
            }
            HStack(spacing: 8) {
                BotDialogButton(title: localizer.text(.commonCancel), identifier: "roles.context.cancel", action: close)
                BotDialogButton(title: localizer.text(.commonSave), kind: .confirm, identifier: "roles.context.save") {
                    if save(settings) { close() } else { saveFailed = true }
                }
                .disabled(badWindow || badTrigger)
                .opacity(badWindow || badTrigger ? 0.5 : 1)
            }
            .padding(.top, 12)
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(verbatim: text).scaledFont(size: 13).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
    }
}

/// A number field in a Bot dialog, as the change-key dialog draws its field: the label above,
/// an ink 6 % fill with 12-point corners, the automatic value as its prompt.
private struct ModelContextField: View {
    let label: String
    @Binding var text: String
    let placeholder: String
    let invalid: Bool
    let identifier: String
    let edited: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: label).scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
            TextField("", text: $text, prompt: Text(verbatim: placeholder).foregroundColor(palette.hintInk))
                .keyboardType(.numberPad)
                .scaledFont(size: 15.5).foregroundStyle(palette.ink).tint(palette.accent)
                .padding(12)
                .background(palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(invalid ? palette.destructive : Color.clear, lineWidth: 1))
                .onChange(of: text) { _, _ in edited() }
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
    }
}
#endif
