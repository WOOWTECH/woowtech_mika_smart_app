import Foundation

/// Words the person sent while a reply was still running (b1 回覆中也能打字, owner 11/29). Android puts them
/// into the running task (ChatViewModel.steer, TaskRun.steer, RunInbox @ea52da87); here they wait under the
/// reply and go as the next message once it ends, like Android's 「將作為下一件事」 for words that reach a
/// task as it finishes. Several waiting ones go as one message, a blank line between them (Android hands
/// them to the same next task). They are kept in memory only.
public struct ChatFollowUp: Identifiable, Equatable, Sendable {
    /// Android SteerState.Next (將作為下一件事) and Cancelled (已取消, after 停止).
    public enum State: Equatable, Sendable { case waiting, cancelled }

    public let id: UUID
    public let text: String
    public fileprivate(set) var state: State
}

public struct ChatFollowUpQueue: Equatable, Sendable {
    /// Oldest first, as they show under the reply. Withdrawn ones are gone.
    public private(set) var items: [ChatFollowUp] = []

    public init() {}

    public var hasWaiting: Bool { items.contains { $0.state == .waiting } }

    /// Adds the trimmed words as waiting; blank words add nothing.
    @discardableResult
    public mutating func enqueue(_ text: String, id: UUID = UUID()) -> ChatFollowUp? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let item = ChatFollowUp(id: id, text: words, state: .waiting)
        items.append(item)
        return item
    }

    /// Android withdrawSteer (收回訊息, and 編輯訊息 before it puts the words back): only a waiting one comes
    /// back; returns its words.
    @discardableResult
    public mutating func withdraw(_ id: UUID) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id && $0.state == .waiting }) else { return nil }
        return items.remove(at: index).text
    }

    /// The waiting words as one message, oldest first with a blank line between, taken out of the queue;
    /// nil when none waits.
    public mutating func takeWaiting() -> String? {
        let waiting = items.filter { $0.state == .waiting }
        guard !waiting.isEmpty else { return nil }
        items.removeAll { $0.state == .waiting }
        return waiting.map(\.text).joined(separator: "\n\n")
    }

    /// 停止: what waits is cancelled; it stays shown, marked 已取消, until the next message.
    public mutating func cancelWaiting() {
        for index in items.indices where items[index].state == .waiting { items[index].state = .cancelled }
    }

    /// A new message or another conversation: nothing stays.
    public mutating func clear() { items = [] }
}
