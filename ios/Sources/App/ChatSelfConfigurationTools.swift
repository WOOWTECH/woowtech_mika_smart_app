import AssistantModels
import AssistantSkills
import Foundation

/// Play's settings_list and settings_set in the chat. Play's TaskRun gives them
/// to a task only while 允許渥屋助理改自己的設定 is on; here they are offered
/// in the ordinary chat request and run in the skill tools step or the MCP
/// step, beside file_create (ChatHostTool).
enum ChatSelfConfigurationTools {
    /// A reply that is exactly one settings command, each top-level key once,
    /// like the chat's other commands.
    static func accepts(_ text: String) -> Bool {
        SelfConfigurationCommand.parse(text) != nil && Self.hasSingleKeys(text)
    }

    static func accepts(_ text: String, toolName: String) -> Bool {
        SelfConfigurationCommand.parse(text)?.toolName == toolName && Self.hasSingleKeys(text)
    }

    /// The ordinary chat's offer while the switch is on; nil otherwise.
    @MainActor static func offer(store: SelfConfigurationStore?) -> String? {
        store?.assistantMayChangeSettings == true ? SelfConfigurationPrompts.offer : nil
    }

    /// The two host tools while the switch is on; none otherwise. A switch
    /// turned off after this gets the tools' not_allowed result.
    @MainActor static func hostTools(store: SelfConfigurationStore?) -> [ChatHostTool] {
        guard let store, store.assistantMayChangeSettings else { return [] }
        func tool(_ name: String, _ instructions: String) -> ChatHostTool {
            ChatHostTool(name: name, instructions: instructions, accepts: { ChatSelfConfigurationTools.accepts($0, toolName: name) },
                         run: { [weak store] raw in
                guard let command = SelfConfigurationCommand.parse(raw) else { return SelfConfigurationTools.invalidArguments }
                return SelfConfigurationTools.run(command, store: store)
            })
        }
        return [tool(SelfConfigurationCommand.listName, SelfConfigurationPrompts.listInStep),
                tool(SelfConfigurationCommand.setName, SelfConfigurationPrompts.setInStep)]
    }

    private static func hasSingleKeys(_ text: String) -> Bool {
        (try? RawCommandEnvelope.fields(in: ChatSkillCommand.unfenced(text))) != nil
    }
}
