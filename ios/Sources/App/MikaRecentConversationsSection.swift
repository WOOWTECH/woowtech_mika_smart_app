import AssistantPersistence
import SwiftUI

private struct DrawerRowIdentity: Hashable {
    let conversationID: UUID
    let isPinned: Bool
}

private extension ArchivedConversation {
    var drawerRowIdentity: DrawerRowIdentity {
        DrawerRowIdentity(conversationID: id, isPinned: pinnedAt != nil)
    }
}

/// Rows for the existing Mika drawer. Only the encrypted archive supplies data;
/// there is no separate drawer store or synthetic unfinished-conversation row.
@MainActor struct MikaRecentConversationsSection: View {
    @ObservedObject var store: ConversationArchiveStore
    @ObservedObject var session: ChatSession
    let localizer: AppLocalizer
    let ink: Color
    let secondaryInk: Color
    let hair: Color
    let onOpen: (ArchivedConversation) -> Void
    @State private var renaming: ArchivedConversation?
    @State private var pinFailed = false
    @State private var pendingDelete: (approval: ArchiveDeletionApproval, title: String)?

    var body: some View {
        let records = store.drawerConversations
        let hasPinned = records.contains { $0.pinnedAt != nil }
        return VStack(alignment: .leading, spacing: 8) {
            Text(localizer.text(.drawerRecentTitle))
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(secondaryInk)
                .padding(.horizontal, 12)
                .accessibilityIdentifier("drawer.recent.title")
            Text(localizer.text(.drawerRecentBoundary))
                .font(.caption2).foregroundStyle(secondaryInk)
                .padding(.horizontal, 12)
                .accessibilityIdentifier("drawer.recent.boundary")
            if pinFailed {
                Text(localizer.text(.drawerRecentPinFailed))
                    .font(.caption).foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("drawer.recent.pin.error")
            }

            if !store.available {
                Text(localizer.text(.drawerRecentUnavailable))
                    .font(.caption).foregroundStyle(secondaryInk)
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("drawer.recent.error")
                Button(localizer.text(.drawerRecentReload)) { store.reload() }
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("drawer.recent.reload")
            } else if store.conversations.isEmpty {
                Text(localizer.text(.drawerRecentEmpty))
                    .font(.caption).foregroundStyle(secondaryInk)
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("drawer.recent.empty")
            } else {
                LazyVStack(spacing: 0) {
                    // Keep the lazy stack's direct child shape stable as the
                    // pinned heading appears or disappears.
                    VStack(spacing: 0) {
                        if hasPinned {
                            Text(localizer.text(.drawerRecentPinned))
                                .font(.caption.weight(.semibold)).foregroundStyle(secondaryInk)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.top, 6)
                                .accessibilityIdentifier("drawer.pinned.title")
                        }
                    }
                    // The same conversation moves between pinned and recent.
                    // Include that transition in the view identity so neither
                    // its menu closure nor accessibility value can retain the
                    // previous row snapshot in the lazy stack.
                    ForEach(records, id: \.drawerRowIdentity) { record in
                        VStack(spacing: 0) {
                            row(record)
                            Rectangle().fill(hair).frame(height: 0.5)
                                .padding(.leading, 12)
                        }
                    }
                }
            }
        }
        .padding(.top, 18).padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drawer.recent.section")
        .sheet(item: $renaming) { record in
            RenameArchivedConversationSheet(record: record, localizer: localizer) { title in
                // The name it has now, not when the sheet opened: a title made meanwhile is replaced too.
                try store.rename(id: record.id, expectedTitle: store.state.conversations.first { $0.id == record.id }?.customTitle,
                                 to: title)
            }
        }
        // Play's DeleteConversationDialog: the chat and its files are deleted.
        .alert(localizer.text(.drawerDeleteTitle), isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        )) {
            Button(localizer.text(.commonCancel), role: .cancel) { pendingDelete = nil }
            Button(localizer.text(.commonDelete), role: .destructive) {
                let approved = pendingDelete?.approval
                pendingDelete = nil
                if let approved { _ = ArchiveDeletionAction.delete(approved: approved, in: session) }
            }
            .accessibilityIdentifier("drawer.recent.delete.confirm")
        } message: {
            let body = localizer.text(.drawerDeleteBody(title: pendingDelete?.title ?? ""))
            let warnings = pendingDelete?.approval.newConversation?.warningKeys.map { localizer.text($0) }
                .joined(separator: "\n")
            Text(body + (warnings.map { "\n" + $0 } ?? ""))
        }
    }

    private func row(_ record: ArchivedConversation) -> some View {
        let current = RecentConversationAccess.isCurrent(record, in: session)
        let block = RecentConversationAccess.block(record, in: session)
        let title = ChatAttachmentLines.title(of: record, localizer: localizer)
        return HStack(spacing: 0) {
            Button { onOpen(record) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: title)
                            .scaledFont(size: 14, weight: .medium)
                            .foregroundStyle(ink)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        if record.pinnedAt != nil {
                            Image(systemName: "pin.fill")
                                .font(.caption2).foregroundStyle(secondaryInk)
                                .accessibilityHidden(true)
                        }
                        // Android marks a branch with its route icon (從另一個對話分支).
                        if record.branchOrigin != nil {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.caption2).foregroundStyle(secondaryInk)
                                .accessibilityHidden(true)
                        }
                        if current {
                            Text(localizer.text(.drawerRecentCurrent))
                                .font(.caption2).foregroundStyle(secondaryInk)
                        }
                    }
                    Text(verbatim: localizer.text(.drawerRecentTurns(count: record.turns.count))
                         + " · " + formattedDate(record.updatedAt))
                        .font(.caption).foregroundStyle(secondaryInk)
                    if !current, let block {
                        Text(localizer.text(block.message))
                            .font(.caption).foregroundStyle(secondaryInk)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!current && block != nil)
            .accessibilityIdentifier("drawer.recent.row." + record.id.uuidString)
            .accessibilityLabel(title)
            .accessibilityValue(accessibilityValue(current: current, block: block, pinned: record.pinnedAt != nil,
                                                   branch: record.branchOrigin != nil))
        }
        // Metadata actions remain available even when switching is unsafe.
        .contextMenu {
            Button(localizer.text(record.pinnedAt == nil ? .drawerRecentPin : .drawerRecentUnpin)) {
                do {
                    try store.setPinned(id: record.id, expectedPinnedAt: record.pinnedAt,
                                        pinned: record.pinnedAt == nil)
                    pinFailed = false
                } catch { pinFailed = true }
            }
            .accessibilityIdentifier("drawer.recent.togglePin." + record.id.uuidString)
            Button(localizer.text(.drawerRecentRename)) { renaming = record }
                .accessibilityIdentifier("drawer.recent.rename." + record.id.uuidString)
            // Play lists every chat here with long-press pin, rename and delete.
            Button(localizer.text(.commonDelete), role: .destructive) {
                if let approval = ArchiveDeletionApproval.capture(id: record.id, in: session) {
                    pendingDelete = (approval, title)
                }
            }
            .disabled(current && session.isSubmitting)
            .accessibilityIdentifier("drawer.recent.delete." + record.id.uuidString)
        }
    }

    private func accessibilityValue(current: Bool, block: RecentConversationBlock?, pinned: Bool, branch: Bool) -> String {
        let status = current ? localizer.text(.drawerRecentCurrent)
            : block.map { localizer.text($0.message) } ?? ""
        // Play: the heading is drawer_pinned (置頂), a row's mark drawer_pinned_mark (已置頂).
        let markers = [pinned ? localizer.text(.drawerRecentPinnedMark) : nil, branch ? localizer.text(.chatBranchOrigin) : nil]
        return ([status] + markers.compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: localizer.language.rawValue)
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

@MainActor private struct RenameArchivedConversationSheet: View {
    let record: ArchivedConversation
    let localizer: AppLocalizer
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var saveFailed = false
    @FocusState private var titleFocused: Bool

    init(record: ArchivedConversation, localizer: AppLocalizer, save: @escaping (String) throws -> Void) {
        self.record = record; self.localizer = localizer; self.save = save
        _draft = State(initialValue: ChatAttachmentLines.title(of: record, localizer: localizer))
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(localizer.text(.drawerRecentRenameTitle), text: $draft)
                    .focused($titleFocused)
                    .accessibilityIdentifier("drawer.rename.field")
                    .onChange(of: draft) { _ in saveFailed = false }
                if !draft.isEmpty && ConversationArchive.normalizedTitle(draft) == nil {
                    Text(localizer.text(.drawerRecentRenameInvalid))
                        .foregroundStyle(.red).accessibilityIdentifier("drawer.rename.invalid")
                }
                if saveFailed {
                    Text(localizer.text(.drawerRecentRenameFailed))
                        .foregroundStyle(.red).accessibilityIdentifier("drawer.rename.error")
                }
            }
            .navigationTitle(localizer.text(.drawerRecentRenameTitle))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localizer.text(.commonCancel)) { dismiss() }
                        .accessibilityIdentifier("drawer.rename.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localizer.text(.commonSave)) {
                        do { try save(draft); dismiss() }
                        catch { saveFailed = true }
                    }
                    .disabled(ConversationArchive.normalizedTitle(draft) == nil)
                    .accessibilityIdentifier("drawer.rename.save")
                }
            }
        }
        .onAppear { titleFocused = true }
    }
}
