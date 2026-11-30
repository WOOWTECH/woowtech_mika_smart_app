#if WOOWTECHBOT
import AssistantMCP
import SwiftUI

/// b15, Android McpServerDialog's transport row: SegmentedControl with 「HTTP」 and 「SSE」 (Android's third,
/// 本機程序, runs in its Linux sandbox and is not offered). Like Android's control and the memory page's copy of
/// it: a filled track, the picked segment raised on the surface colour, 32 high, 13.5 medium.
struct MCPTransportPicker: View {
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.colorScheme) private var scheme
    @Binding var transport: MCPTransportKind
    /// Android's feedback.edited(): picking clears the result line.
    let changed: () -> Void

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        HStack(spacing: 0) {
            segment(.streamableHTTP, title: .mcpTransportHTTP, id: "mcp.dialog.transport.http", palette: palette)
            segment(.legacySSE, title: .mcpTransportSSE, id: "mcp.dialog.transport.sse", palette: palette)
        }
        .padding(2)
        .background(palette.glass, in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 10)
    }

    private func segment(_ kind: MCPTransportKind, title: AppText, id: String, palette: MikaVisualPalette) -> some View {
        let picked = transport == kind
        return Button {
            guard !picked else { return }
            transport = kind
            changed()
        } label: {
            Text(localizer.text(title))
                .scaledFont(size: 13.5, weight: .medium)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(picked ? palette.ink : palette.secondaryInk)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background {
                    if picked {
                        RoundedRectangle(cornerRadius: 8).fill(palette.surface)
                            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 1, y: 0.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(kind == .legacySSE ? localizer.text(.mcpTransportLegacySSE) : "")
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
#endif
