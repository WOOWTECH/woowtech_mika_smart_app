#if WOOWTECHBOT
import AssistantModels
import SwiftUI

/// Which dialog of a role is open (b9 思考強度, b10 上下文與壓縮).
enum ModelRoleOptionDialog: Identifiable {
    case reasoning, context
    var id: Self { self }
}

/// Android RolesSection's line under a role card: 「思考強度 · 預設 ›」 and 「上下文與壓縮 ›」
/// for a role with a model of its own, or the note that 用主模型 follows the main model's level.
/// The first launch shows only 思考強度, as Android's setup page does.
struct ModelRoleOptionsRow: View {
    @ObservedObject var session: ChatSession
    let role: ModelRole
    let onboarding: Bool
    let localizer: AppLocalizer
    @State private var open: ModelRoleOptionDialog?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        let document = session.providerDocument
        let saved = document.roles.reasoningEffort(role)
        let reasoning = document.reasoningOptions(for: role)?.offersChoice(saved: saved) == true
        Group {
            if document.followsMain(role) {
                if reasoning {
                    Text(verbatim: localizer.text(.modelReasoningInherit))
                        .scaledFont(size: 12).foregroundStyle(colors.hint)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 70).padding(.trailing, 16).padding(.bottom, 12)
                        .accessibilityIdentifier("roles.reasoning.inherit." + role.rawValue)
                }
            } else if document.explicitModel(for: role) != nil, reasoning || !onboarding {
                VStack(spacing: 0) {
                    Rectangle().fill(colors.hair).frame(height: 0.5)
                    HStack(spacing: 0) {
                        if reasoning {
                            ModelRoleOptionButton(title: localizer.text(.modelReasoningTitle(value: localizer.reasoningLevel(saved))),
                                                  identifier: "roles.reasoning." + role.rawValue) { show(.reasoning) }
                        }
                        if reasoning && !onboarding { Rectangle().fill(colors.hair).frame(width: 0.5, height: 14) }
                        if !onboarding {
                            ModelRoleOptionButton(title: localizer.text(.modelContextTitle),
                                                  identifier: "roles.context." + role.rawValue) { show(.context) }
                        }
                    }
                }
                .padding(.leading, 70).padding(.trailing, 16)
                .disabled(session.isSubmitting)
            }
        }
        // The page's own dialog host is not this row's to change, so the Bot dialog comes on a
        // clear full-screen cover that the page shows through.
        .fullScreenCover(item: Binding(get: { open }, set: { show($0) })) { dialog in
            ModelRoleOptionCover(dismiss: { show(nil) }) { content(for: dialog) }
                .presentationBackground(.clear)
        }
    }

    @ViewBuilder private func content(for dialog: ModelRoleOptionDialog) -> some View {
        let document = session.providerDocument
        switch dialog {
        case .reasoning:
            if let options = document.reasoningOptions(for: role) {
                // Android: choosing saves at once and closes.
                ModelReasoningDialog(role: role, options: options, selected: document.roles.reasoningEffort(role), localizer: localizer,
                                     choose: { level in session.setReasoningEffort(level, for: role); show(nil) },
                                     close: { show(nil) })
            }
        case .context:
            if let ref = document.explicitModel(for: role) {
                ModelContextDialog(model: ref.model, modelWindow: document.modelWindow(for: ref), saved: document.contextSettings(for: ref),
                                   localizer: localizer, save: { session.setModelContext($0, for: ref) }, close: { show(nil) })
            }
        }
    }

    /// Without the cover's slide: the dialog fades in on it, as botDialog does.
    private func show(_ dialog: ModelRoleOptionDialog?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { open = dialog }
    }
}

/// The cover's content: BotDialogHost draws the dim and the dialog over the clear cover and fades
/// them in once it is up; tapping the dim closes it.
private struct ModelRoleOptionCover<Dialog: View>: View {
    let dismiss: () -> Void
    @ViewBuilder let dialog: () -> Dialog
    @State private var shown = false

    var body: some View {
        Color.clear.ignoresSafeArea()
            .botDialog(isPresented: shown, dismiss: dismiss, dialog: dialog)
            .onAppear { shown = true }
    }
}

/// Android ModelOptionButton: a quiet 44-point line, its text centred, then the arrow.
private struct ModelRoleOptionButton: View {
    let title: String
    let identifier: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = MikaSettingsPalette(scheme: scheme)
        Button(action: action) {
            HStack(spacing: 4) {
                Text(verbatim: title).scaledFont(size: 13).foregroundStyle(colors.secondary)
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity)
                Image(systemName: "chevron.right").scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(colors.hint).accessibilityHidden(true)
            }
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
#endif
