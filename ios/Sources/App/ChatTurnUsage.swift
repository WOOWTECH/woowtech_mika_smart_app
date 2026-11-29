#if WOOWTECHBOT
import AssistantModels
import AssistantPersistence
import SwiftUI

/// The chat's token usage, as Android shows it (ChatTokens.kt, ChatScreen DoneLine, ChatCopy.subtitle): an ended
/// turn's line above its answer, and the header's line under the name. Numbers are written as on the Token usage
/// page (TokenAmount).
enum ChatUsageCopy {
    /// 「1.23 萬 Token」.
    static func amount(_ tokens: Int64, _ localizer: AppLocalizer) -> String {
        localizer.text(.usageTokenAmount(amount: TokenAmount.text(tokens, chinese: localizer.language != .english)))
    }

    /// Android RunTimelineViewModel.duration: 「12 秒」, 「1 分 5 秒」.
    static func duration(_ milliseconds: Int64, _ localizer: AppLocalizer) -> String {
        let seconds = Int(clamping: max(0, milliseconds / 1000))
        return seconds < 60 ? localizer.text(.chatTurnSeconds(seconds: seconds))
            : localizer.text(.chatTurnMinutesSeconds(minutes: seconds / 60, seconds: seconds % 60))
    }

    /// 「12 秒 · 1.23 萬 Token」: the elapsed time on every turn (owner 11/29), the tokens when any were reported.
    static func turn(_ metrics: ArchivedTurnMetrics, _ localizer: AppLocalizer) -> String {
        let time = duration(metrics.elapsedMilliseconds, localizer)
        return metrics.tokens.map { time + " · " + amount($0, localizer) } ?? time
    }

    /// The header's line: 「正在處理」 while a reply runs, otherwise what this chat's turns add up to
    /// (「本對話共 8.6 萬 Token」, 「本對話至少 …」 when a turn is missing); nil when nothing was reported.
    @MainActor static func subtitle(_ session: ChatSession, _ localizer: AppLocalizer) -> String? {
        if session.isSubmitting { return localizer.text(.chatTurnWorking) }
        let turns = session.entries.filter { $0.role == "assistant" }.map(\.metrics)
        guard let total = ConversationTokenTotal.of(turns) else { return nil }
        let written = amount(total.tokens, localizer)
        return localizer.text(total.partial ? .chatConversationTokensPartial(amount: written) : .chatConversationTokens(amount: written))
    }
}

/// Android DoneLine: a 16-point check (an answered turn only) and the line in 13-point hint ink, above the answer.
struct ChatTurnSummaryRow: View {
    let text: String
    let answered: Bool
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            if answered {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                    .frame(width: 16, height: 16).accessibilityHidden(true)
            }
            Text(verbatim: text).scaledFont(size: 13)
        }
        .foregroundStyle(tint)
        .frame(minHeight: 28, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Android BotUiChatHeader's line under the name capsule: 12 points in hint ink, from 60 points, on the page colour.
struct ChatUsageSubtitle: View {
    let text: String
    let tint: Color
    let background: Color

    var body: some View {
        Text(verbatim: text).scaledFont(size: 12).foregroundStyle(tint).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 60).padding(.trailing, 16).padding(.bottom, 6)
            .background(background)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityIdentifier("usage.chat.subtitle")
    }
}
#endif
