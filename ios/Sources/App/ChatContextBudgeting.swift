import AssistantBrowser
import AssistantModels
import AssistantSkills
import Foundation

/// b10 上下文與壓縮: what the chat's context window is measured against
/// (Android ContextCompressor's fixed overhead, ProviderStore.modelFor's window).
extension ChatSession {
    /// The main model's lines (Android ProviderStore.modelFor). A single v1
    /// record names no provider, so its model is taken to have 64 000.
    func mainContextLimits() -> ModelContextLimits {
        guard let main = savedSettings, let providerID = main.providerID else {
            return .of(window: ModelContextLimits.defaultWindow)
        }
        return providerDocument.contextLimits(for: ModelRef(providerID: providerID, model: main.model))
    }

    /// What every request of this turn sends besides the conversation, estimated
    /// unscaled: the system prompt with the plain chat's offers (the MCP catalog as
    /// the last request had it, since this request connects its servers later), and
    /// room for the attachments, which join the prompt once they are read.
    func contextOverheadTokens(mcpInstructions: String?, attachments: [ChatAttachmentItem],
                               promptBytes: Int, contextBytes: Int) -> Int {
        let web = webTaskEnvironment?().map { ChatWebTaskPrompts.entryInstructions(searchTemplate: $0.searchTemplate) }
        let offer = Self.plainChatOffer(skills: ChatSkillPrompts.entry(index: chatSkillCatalog().index(), plainChat: true,
                                                                       mcpOffered: mcpInstructions != nil),
                                        files: fileTool?.offer, settings: ChatSelfConfigurationTools.offer(store: selfConfiguration),
                                        web: web, mcp: mcpInstructions)
        let system = ModelTokenEstimate.of(AISafetyRules.systemMessage(instructions: offer).content)
        let photos = attachments.filter { $0.kind == .photo }.count
        // A quarter of a token a byte, for Latin and CJK text alike (ModelTokenEstimate).
        let files = attachments.contains { $0.kind == .file }
            ? ChatAttachmentPreparation.textBudget(promptBytes: promptBytes, contextBytes: contextBytes) / 4 : 0
        return system + photos * ModelTokenEstimate.imageTokens + files
    }
}
