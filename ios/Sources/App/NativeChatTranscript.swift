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
    @State private var measuredLayout: NativeTranscriptLayout?
    private enum Anchor { case bottom }

    var body: some View {
        let revision = NativeTranscriptRevision(messages: messages, conversation: conversation, latestRequest: latestRequest)
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { message in
                            content(message).id(message.id).background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: NativeTranscriptLayoutPreference.self,
                                        value: NativeTranscriptLayout(revision: revision, viewport: viewport.size,
                                            rows: [message.id: geometry.frame(in: .named("nativeTranscript"))]))
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id(Anchor.bottom)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: NativeTranscriptLayoutPreference.self,
                                value: NativeTranscriptLayout(revision: revision, viewport: viewport.size,
                                    contentFrame: geometry.frame(in: .named("nativeTranscript"))))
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
                .onPreferenceChange(NativeTranscriptLayoutPreference.self) { layout in
                    accept(layout, revision: revision, proxy: proxy)
                }
                .onChange(of: conversation) { _, _ in
                    followsLatest = true; hasNewMessages = false; userScrolled = false
                    proxy.scrollTo(Anchor.bottom, anchor: .bottom)
                }
                .onChange(of: latestRequest) { _, _ in
                    followsLatest = true; hasNewMessages = false; userScrolled = false
                    proxy.scrollTo(Anchor.bottom, anchor: .bottom)
                }
                .onChange(of: viewport.size) { _, _ in
                    if followsLatest && !dragging { proxy.scrollTo(Anchor.bottom, anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !followsLatest && !messages.isEmpty {
                        Button {
                            followsLatest = true; hasNewMessages = false; userScrolled = false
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

    private func accept(_ layout: NativeTranscriptLayout?, revision: NativeTranscriptRevision, proxy: ScrollViewProxy) {
        guard let layout, layout.revision == revision, let frame = layout.contentFrame,
              layout.viewport.height > 0, Set(layout.rows.keys) == Set(revision.messages.map(\.id)) else { return }
        let previous = measuredLayout
        // Keep the previous complete snapshot locally while accepting the new one;
        // anchor selection never depends on a separate message callback's ordering.
        measuredLayout = layout
        let resized = frame.size != contentFrame.size || previous?.viewport != layout.viewport
        contentFrame = frame
        let changedContext = previous?.revision.conversation != revision.conversation ||
            previous?.revision.latestRequest != revision.latestRequest
        let changedMessages = previous?.revision.messages != revision.messages
        if changedContext {
            followsLatest = true; hasNewMessages = false; userScrolled = false
        }
        if followsLatest {
            if !dragging && (resized || changedMessages || changedContext) {
                proxy.scrollTo(Anchor.bottom, anchor: .bottom)
            }
        } else if changedMessages {
            hasNewMessages = true
            if let previous, !changedContext,
               previous.revision.messages.first?.id != revision.messages.first?.id,
               let row = retainedAnchor(in: previous, next: layout), let nextFrame = layout.rows[row.id] {
                // scrollTo aligns the same fraction of row and viewport:
                // savedTop = fraction * (viewportHeight - newRowHeight).
                // A spanning tall row has a negative numerator and denominator.
                let difference = layout.viewport.height - nextFrame.height
                let fraction = abs(difference) < 0.5 ? 0 : row.top / difference
                // Partial rows can require a point outside the unit square. Use
                // the nearest edge; equal heights also align top, once, with no retry.
                proxy.scrollTo(row.id, anchor: UnitPoint(x: 0, y: min(1, max(0, fraction))))
            }
        }
        // Re-evaluate following on offset changes within the same measured page
        // (including deceleration), not the intermediate layout of a rollover.
        if !dragging && !resized && !changedMessages && !changedContext && userScrolled {
            followsLatest = nearBottom(frame, viewport: layout.viewport)
            if followsLatest { hasNewMessages = false }
        }
    }

    private func retainedAnchor(in previous: NativeTranscriptLayout, next: NativeTranscriptLayout) -> (id: String, top: CGFloat)? {
        let height = previous.viewport.height
        let visible = previous.rows.filter {
            next.rows[$0.key] != nil && $0.value.height > 0 && $0.value.maxY > 0 && $0.value.minY < height
        }.sorted { $0.value.minY < $1.value.minY }
        let row = visible.first { $0.value.minY >= 0 && $0.value.maxY <= height }
            ?? visible.first { $0.value.minY <= 0 && $0.value.maxY >= height }
            ?? visible.first
        return row.map { (id: $0.key, top: $0.value.minY) }
    }

    private func nearBottom(_ frame: CGRect, viewport: CGSize) -> Bool {
        frame.height > 0 && frame.maxY <= viewport.height + 32
    }
}

/// Exact value snapshots also distinguish patches that keep the same IDs/count.
/// Arrays share their storage until changed; no hash or generated render ID is used.
private struct NativeTranscriptRevision: Equatable {
    let messages: [BotNativeMessage]
    let conversation: String?
    let latestRequest: UUID
}

private struct NativeTranscriptLayout: Equatable {
    let revision: NativeTranscriptRevision
    let viewport: CGSize
    var rows: [String: CGRect] = [:]
    var contentFrame: CGRect? = nil
}

private struct NativeTranscriptLayoutPreference: PreferenceKey {
    static var defaultValue: NativeTranscriptLayout? = nil
    static func reduce(value: inout NativeTranscriptLayout?, nextValue: () -> NativeTranscriptLayout?) {
        guard let next = nextValue() else { return }
        guard value?.revision == next.revision, value?.viewport == next.viewport else { value = next; return }
        value?.rows.merge(next.rows, uniquingKeysWith: { _, next in next })
        if let frame = next.contentFrame { value?.contentFrame = frame }
    }
}
