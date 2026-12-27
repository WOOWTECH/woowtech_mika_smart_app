import XCTest
import AssistantBrowser
import AssistantDocuments
import AssistantSkills
@testable import WoowAssistant

/// The App's host tools as the App Store app runs them to match Play 0.1.37-play.10 (owner 12/27,
/// docs/play-parity-20261227/platform-diff.md): file_create makes PDF only without Office files (D9), and Play's
/// settings_list and settings_set exist only while 允許渥屋助理改自己的設定 is on (B4e). The chat routing of the
/// settings tools is checked in ChatStreamingChecks.settingsToolsFollowTheSwitch.
@MainActor final class PlayParityHostToolsTests: XCTestCase {
    private var folder: URL!
    private var suite: String!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("woow-play-parity-" + UUID().uuidString)
        suite = "woow.play-parity.check." + UUID().uuidString
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func store() -> ChatCreatedFileStore { ChatCreatedFileStore(folder: PendingFileFolder(root: folder)) }

    private func result(_ outcome: ChatFileToolOutcome) throws -> [String: Any] {
        let text: String
        switch outcome {
        case .created(_, let result), .failed(let result): text = result
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
    }

    // MARK: file_create without Office files (D9)

    func testWithoutOfficeFilesTheOfferIsPDFOnly() {
        let pdfOnly = ChatFileCreation.tool(store: store(), officeFiles: false)
        XCTAssertEqual(pdfOnly.offer, DocumentCreationPrompts.pdfOffer)
        XCTAssertEqual(pdfOnly.inStep, DocumentCreationPrompts.pdfInStep)
        let office = ChatFileCreation.tool(store: store(), officeFiles: true)
        XCTAssertEqual(office.offer, DocumentCreationPrompts.offer)
        XCTAssertEqual(office.inStep, DocumentCreationPrompts.inStep)
    }

    /// A model that asks for another format anyway gets unsupported_format and no file, whatever the offer said.
    func testAnotherFormatIsRefusedWithoutOfficeFiles() async throws {
        let commands = [
            #"{"action":"file_create","arguments":{"format":"docx","file_name":"report","markdown":"Hello"}}"#,
            #"{"action":"file_create","arguments":{"format":"zip","file_name":"bundle","entries":[{"name":"a.txt","text":"a"}]}}"#,
            #"{"action":"file_create","arguments":{"format":"wav","file_name":"beat","beat":{"seconds":2,"bpm":60,"accent_every_seconds":1}}}"#,
        ]
        let files = store()
        for command in commands {
            let outcome = await ChatFileCreation.make(command, earlier: [:], language: "zh-Hant", store: files, officeFiles: false)
            guard case .failed = outcome else { return XCTFail("a file was made: " + command) }
            let object = try result(outcome)
            XCTAssertEqual(object["error"] as? String, "unsupported_format", command)
            XCTAssertEqual(object["ok"] as? Bool, false, command)
            XCTAssertTrue((object["message"] as? String)?.contains("PDF") == true, command)
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertTrue(left.filter { !$0.hasPrefix(".") }.isEmpty, "nothing was written: \(left)")
    }

    /// A format the parser does not know is explained without the formats this app does not make.
    func testAnUnknownFormatNamesPDFOnly() async throws {
        let command = #"{"action":"file_create","arguments":{"format":"doc","file_name":"report","markdown":"Hello"}}"#
        let outcome = await ChatFileCreation.make(command, earlier: [:], language: "en", store: store(), officeFiles: false)
        let object = try result(outcome)
        XCTAssertEqual(object["error"] as? String, "invalid_format")
        XCTAssertEqual(object["message"] as? String, "No file was made: format must be pdf.")
    }

    /// The guard is the switch, not the format: a PDF is still made without Office files, a docx with them.
    func testPDFStillMadeAndOfficeFilesWhenOn() async throws {
        let files = store()
        let pdf = await ChatFileCreation.make(
            #"{"action":"file_create","arguments":{"format":"pdf","file_name":"report","markdown":"Hello"}}"#,
            earlier: [:], language: "en", store: files, officeFiles: false)
        guard case .created(let made, _) = pdf else { return XCTFail("no PDF: \(pdf)") }
        XCTAssertTrue(made.name.hasSuffix(".pdf"))
        let docx = await ChatFileCreation.make(
            #"{"action":"file_create","arguments":{"format":"docx","file_name":"notes","markdown":"Hello"}}"#,
            earlier: [:], language: "en", store: files, officeFiles: true)
        guard case .created(let word, _) = docx else { return XCTFail("no docx: \(docx)") }
        XCTAssertTrue(word.name.hasSuffix(".docx"))
    }

    // MARK: settings_list and settings_set (B4e)

    func testTheSettingsToolsExistOnlyWhileTheSwitchIsOn() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = SelfConfigurationStore(defaults: defaults)
        XCTAssertNil(ChatSelfConfigurationTools.offer(store: nil))
        XCTAssertTrue(ChatSelfConfigurationTools.hostTools(store: nil).isEmpty)
        XCTAssertNil(ChatSelfConfigurationTools.offer(store: settings), "off by default, as Play")
        XCTAssertTrue(ChatSelfConfigurationTools.hostTools(store: settings).isEmpty)
        XCTAssertFalse(ChatSession.chatSkillToolNames(memoryOn: false).contains(SelfConfigurationCommand.setName))

        settings.setAssistantMayChangeSettingsFromUser(true)
        XCTAssertEqual(ChatSelfConfigurationTools.offer(store: settings), SelfConfigurationPrompts.offer)
        let tools = ChatSelfConfigurationTools.hostTools(store: settings)
        XCTAssertEqual(tools.map(\.name), [SelfConfigurationCommand.listName, SelfConfigurationCommand.setName])
        XCTAssertTrue(ChatSession.chatSkillToolNames(memoryOn: false, settingsOn: true).isSuperset(of: SelfConfigurationCommand.toolNames))

        let list = #"{"action":"settings_list","arguments":{}}"#
        let set = #"{"action":"settings_set","arguments":{"key":"appearance","value":"dark"}}"#
        XCTAssertTrue(ChatSelfConfigurationTools.accepts(list) && ChatSelfConfigurationTools.accepts(set))
        XCTAssertTrue(tools[0].accepts(list) && !tools[0].accepts(set), "each tool takes its own command")
        XCTAssertTrue(tools[1].accepts(set) && !tools[1].accepts(list))
        XCTAssertFalse(ChatSelfConfigurationTools.accepts(#"{"action":"settings_set","arguments":{},"arguments":{}}"#),
                       "a repeated top-level key is refused")
        let changed = await tools[1].run(set)
        XCTAssertTrue(changed.contains(#""ok":true"#) && changed.contains(#""value":"dark""#), changed)
        XCTAssertEqual(settings.appearance, .dark)

        // Turned off after the offer: nothing runs.
        settings.setAssistantMayChangeSettingsFromUser(false)
        let refused = await tools[1].run(#"{"action":"settings_set","arguments":{"key":"appearance","value":"light"}}"#)
        XCTAssertEqual(refused, SelfConfigurationTools.notAllowed)
        XCTAssertEqual(settings.appearance, .dark)
    }
}
