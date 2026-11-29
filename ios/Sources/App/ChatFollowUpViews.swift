#if WOOWTECHBOT
import AssistantDomain
import SwiftUI
import UIKit

/// b1 回覆中也能打字 (queue version, owner 11/29): what was sent while a reply runs, under it in the
/// transcript. Android ChatScreen's exchange() puts the steers that have not reached the model after the
/// reply growing above them, each a UserBubble with its note below (MikaType.Hint, ink3); the note here is
/// 將作為下一件事, or 已取消 after 停止. Long-press: 複製, 編輯訊息 while the composer is empty (Android canEdit),
/// and 收回訊息, the same entries as VoiceOver actions.
struct ChatFollowUpBubbles: View {
    @ObservedObject var session: ChatSession
    let palette: MikaVisualPalette
    let text: ChatMessageMenuText
    let fontSize: CGFloat
    let toast: (String) -> Void
    /// 編輯訊息 put the words back: the composer takes the keyboard.
    let edited: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 16) {
            ForEach(Array(session.followUps.items.enumerated()), id: \.element.id) { index, item in
                bubble(item, index: index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func bubble(_ item: ChatFollowUp, index: Int) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            // Android Direct: your own message is a tail-less 18-point bubble at most 80 % of the row wide.
            BotFractionWidth(fraction: 0.8) {
                Text(item.text)
                    .font(.system(size: fontSize)).lineSpacing(1)
                    .foregroundStyle(palette.onUserBubble)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18))
                    .contextMenu { actions(item) }
                    .accessibilityActions { actions(item) }
                    .accessibilityIdentifier("chat.followUp.\(index)")
            }
            Text(text.localizer.text(item.state == .waiting ? .chatFollowUpNext : .chatFollowUpCancelled))
                .scaledFont(size: 12).foregroundStyle(palette.hintInk)
                .padding(.trailing, 4)
                .accessibilityIdentifier("chat.followUp.\(index).status")
        }
    }

    @ViewBuilder private func actions(_ item: ChatFollowUp) -> some View {
        Button {
            UIPasteboard.general.string = item.text
            toast(text.copied)
        } label: { Label(text.copy, systemImage: "doc.on.doc") }
            .accessibilityIdentifier("chat.followUpMenu.copy")
        if item.state == .waiting {
            if session.canEditFollowUp(item.id) {
                Button { if session.editFollowUp(item.id) { edited() } } label: {
                    Label(text.localizer.text(.chatEditMessage), systemImage: "pencil")
                }
                .accessibilityIdentifier("chat.followUpMenu.edit")
            }
            Button { _ = session.withdrawFollowUp(item.id) } label: {
                Label(text.localizer.text(.chatWithdrawMessage), systemImage: "xmark")
            }
            .accessibilityIdentifier("chat.followUpMenu.withdraw")
        }
    }
}
#endif
