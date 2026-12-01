import SwiftUI

/// A bounded page of messages. Eager layout keeps the bottom anchor accurate even
/// when an older message contains a code block taller than the entire viewport.
struct NativeChatTranscript<Content: View>: View {
    let messages: [BotNativeMessage]
    let conversation: String?
    let latestRequest: UUID
    let latestLabel: String
    let newMessagesLabel: String
    @ViewBuilder let content: (BotNativeMessage) -> Content
    @State private var followsLatest = true
    @State private var hasNewMessages = false
    @State private var dragging = false
    @State private var userScrolled = false
    @State private var contentFrame = CGRect.zero
    @State private var rowFrames: [String: CGRect] = [:]
    @State private var restore: (id: String, top: CGFloat)?
    private enum Anchor { case bottom }

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { message in
                            content(message).id(message.id).background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: NativeTranscriptRows.self,
                                        value: [message.id: geometry.frame(in: .named("nativeTranscript"))])
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id(Anchor.bottom)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: NativeTranscriptFrame.self,
                                value: geometry.frame(in: .named("nativeTranscript")))
                        }
                    }
                }
                .coordinateSpace(name: "nativeTranscript")
                .defaultScrollAnchor(followsLatest ? .bottom : nil)
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("bot.native.messages")
                .simultaneousGesture(DragGesture(minimumDistance: 3)
                    .onChanged { _ in dragging = true; userScrolled = true; followsLatest = false }
                    .onEnded { _ in
                        dragging = false
                        followsLatest = nearBottom(contentFrame, viewport: viewport.size)
                    })
                .onPreferenceChange(NativeTranscriptFrame.self) { frame in
                    let resized = frame.size != contentFrame.size
                    contentFrame = frame
                    if resized && followsLatest && !dragging { proxy.scrollTo(Anchor.bottom, anchor: .bottom) }
                    // Offset changes after the finger lifts include deceleration.
                    // They must also turn following off when the reader moves away.
                    if !dragging && !resized && userScrolled {
                        followsLatest = nearBottom(frame, viewport: viewport.size)
                        if followsLatest { hasNewMessages = false }
                    }
                }
                .onPreferenceChange(NativeTranscriptRows.self) { frames in
                    rowFrames = frames
                    if let restore, let frame = frames[restore.id], viewport.size.height != frame.height {
                        self.restore = nil
                        let fraction = restore.top / (viewport.size.height - frame.height)
                        proxy.scrollTo(restore.id, anchor: UnitPoint(x: 0, y: fraction))
                    }
                }
                .onChange(of: messages) { old, next in
                    if followsLatest { proxy.scrollTo(Anchor.bottom, anchor: .bottom) }
                    else {
                        hasNewMessages = true
                        // A full server page can drop its leading rows. Preserve a
                        // retained visible row's exact viewport offset across that layout.
                        if old.first?.id != next.first?.id {
                            let retained = Set(next.map(\.id))
                            if let row = rowFrames.filter({ retained.contains($0.key) && $0.value.minY >= 0 &&
                                $0.value.maxY <= viewport.size.height }).min(by: { $0.value.minY < $1.value.minY }) {
                                restore = (row.key, row.value.minY)
                            }
                        }
                    }
                }
                .onChange(of: conversation) { _, _ in
                    followsLatest = true; hasNewMessages = false; userScrolled = false; restore = nil
                    proxy.scrollTo(Anchor.bottom, anchor: .bottom)
                }
                .onChange(of: latestRequest) { _, _ in
                    followsLatest = true; hasNewMessages = false; userScrolled = false; restore = nil
                    proxy.scrollTo(Anchor.bottom, anchor: .bottom)
                }
                .onChange(of: viewport.size) { _, _ in
                    if followsLatest && !dragging { proxy.scrollTo(Anchor.bottom, anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !followsLatest && !messages.isEmpty {
                        Button {
                            followsLatest = true; hasNewMessages = false; userScrolled = false; restore = nil
                            proxy.scrollTo(Anchor.bottom, anchor: .bottom)
                        } label: {
                            Label(hasNewMessages ? newMessagesLabel : latestLabel, systemImage: "arrow.down")
                                .padding(.horizontal, 14).padding(.vertical, 10)
                        }
                        .buttonStyle(.plain).background(.regularMaterial, in: Capsule())
                        .accessibilityIdentifier("bot.native.latest")
                        .padding(12)
                    }
                }
            }
        }
    }

    private func nearBottom(_ frame: CGRect, viewport: CGSize) -> Bool {
        frame.height > 0 && frame.maxY <= viewport.height + 32
    }
}

private struct NativeTranscriptFrame: PreferenceKey {
    static var defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private struct NativeTranscriptRows: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
