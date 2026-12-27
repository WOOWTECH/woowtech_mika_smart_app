import XCTest
import AssistantBrowser
import AssistantDocuments
import AssistantSkills
@testable import WoowAssistant

/// The App's host tools as the App Store app runs them to match Play 0.1.37-play.10 (owner 12/27,
/// docs/play-parity-20261227/platform-diff.md): file_create makes PDF, HTML and CSV only without Office files, as
/// Play's create_document (D8, D9), and Play's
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

    private func command(_ arguments: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["action": "file_create", "arguments": arguments])
        return String(decoding: data, as: UTF8.self)
    }

    private func result(_ outcome: ChatFileToolOutcome) throws -> [String: Any] {
        let text: String
        switch outcome {
        case .created(_, let result), .failed(let result): text = result
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
    }

    // MARK: file_create without Office files (D8, D9)

    func testWithoutOfficeFilesTheOfferIsPlaysFormats() {
        let storeTool = ChatFileCreation.tool(store: store(), officeFiles: false)
        XCTAssertEqual(storeTool.offer, DocumentCreationPrompts.storeOffer)
        XCTAssertEqual(storeTool.inStep, DocumentCreationPrompts.storeInStep)
        XCTAssertEqual(ChatFileCreation.storeFormats, [.pdf, .html, .csv], "Play's create_document enum")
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
            let message = try XCTUnwrap(object["message"] as? String, command)
            XCTAssertTrue(message.contains("PDF") && message.contains("HTML") && message.contains("CSV"), command)
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertTrue(left.filter { !$0.hasPrefix(".") }.isEmpty, "nothing was written: \(left)")
    }

    /// A format the parser does not know is explained without the formats this app does not make.
    func testAnUnknownFormatNamesPlaysFormats() async throws {
        let command = #"{"action":"file_create","arguments":{"format":"doc","file_name":"report","markdown":"Hello"}}"#
        let outcome = await ChatFileCreation.make(command, earlier: [:], language: "en", store: store(), officeFiles: false)
        let object = try result(outcome)
        XCTAssertEqual(object["error"] as? String, "invalid_format")
        XCTAssertEqual(object["message"] as? String, "No file was made: format must be pdf, html or csv.")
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

    /// D8: HTML and CSV are made without Office files, with Play's content rules (Document.html, Document.csv).
    func testHTMLAndCSVAreMadeWithoutOfficeFiles() async throws {
        let files = store()
        let markdown = "## 摘要\n\n<script>alert(1)</script> & 說明\n\n| 品名 | 公式 |\n| --- | --- |\n| 蘋果 | =1+1 |"
        let html = await ChatFileCreation.make(
            try command(["format": "html", "file_name": "報告", "markdown": "# 報告\n\n" + markdown]),
            earlier: [:], language: "zh-Hant", store: files, officeFiles: false)
        guard case .created(let page, _) = html else { return XCTFail("no HTML: \(html)") }
        XCTAssertEqual(page.name, "報告.html")
        XCTAssertEqual(page.format, "html")
        let text = try String(contentsOf: page.url, encoding: .utf8)
        XCTAssertTrue(text.contains("Content-Security-Policy") && text.contains("default-src 'none'"), "nothing is loaded")
        XCTAssertTrue(text.contains("&lt;script&gt;alert(1)&lt;/script&gt; &amp; 說明"), "text is literal, not HTML")
        XCTAssertFalse(text.contains("<script>"))
        XCTAssertTrue(text.contains("<th scope=\"col\">品名</th>") && text.contains("<td>=1+1</td>"))
        XCTAssertNil(try result(html)["notice"], "only CSV carries the notice")

        let csv = await ChatFileCreation.make(
            try command(["format": "csv", "file_name": "清單.csv", "markdown": markdown]),
            earlier: [:], language: "zh-Hant", store: files, officeFiles: false)
        guard case .created(let table, _) = csv else { return XCTFail("no CSV: \(csv)") }
        XCTAssertEqual(table.name, "清單.csv")
        XCTAssertEqual(table.format, "csv")
        let data = try Data(contentsOf: table.url)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "\u{FEFF}\"品名\",\"公式\"\r\n\"蘋果\",\"'=1+1\"\r\n",
                       "UTF-8 BOM, CRLF, every field quoted, a formula behind an apostrophe")
        let object = try result(csv)
        XCTAssertEqual(object["format"] as? String, "csv")
        XCTAssertEqual(object["notice"] as? String, DocumentCreationResult.csvNotice)
        XCTAssertEqual(DocumentCreationResult.csvNotice,
                       "UTF-8 BOM; formula-like fields are prefixed with an apostrophe. Spreadsheet software may convert dates or leading zeros.")
    }

    /// D8: CSV picks one table, as Play: none is refused, several need table_index, and the index must exist.
    func testCSVTableSelectionFollowsPlay() async throws {
        let files = store()
        func make(_ arguments: String) async throws -> (ChatFileToolOutcome, [String: Any]) {
            let outcome = await ChatFileCreation.make(#"{"action":"file_create","arguments":{"format":"csv","file_name":"t","# + arguments + "}}",
                                                      earlier: [:], language: "en", store: files, officeFiles: false)
            return (outcome, try result(outcome))
        }
        let two = #""markdown":"| a | x |\n| --- | --- |\n| 1 | y |\n\n| b | z |\n| --- | --- |\n| 2 | w |""#
        let none = try await make(#""markdown":"Just a paragraph.""#)
        XCTAssertEqual(none.1["error"] as? String, "no_table")
        let ambiguous = try await make(two)
        XCTAssertEqual(ambiguous.1["error"] as? String, "table_index_required")
        let outside = try await make(two + #","table_index":2"#)
        XCTAssertEqual(outside.1["error"] as? String, "invalid_table_index")
        let second = try await make(two + #","table_index":1"#)
        guard case .created(let file, _) = second.0 else { return XCTFail("no CSV: \(second.1)") }
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "\u{FEFF}\"b\",\"z\"\r\n\"2\",\"w\"\r\n")
        let wrongType = try await make(#""markdown":"| a | x |\n| --- | --- |\n| 1 | y |","table_index":"0""#)
        XCTAssertEqual(wrongType.1["error"] as? String, "invalid_arguments")
        let notCSV = await ChatFileCreation.make(
            #"{"action":"file_create","arguments":{"format":"pdf","file_name":"t","markdown":"| a | x |\n| --- | --- |\n| 1 | y |","table_index":0}}"#,
            earlier: [:], language: "en", store: files, officeFiles: false)
        XCTAssertEqual(try result(notCSV)["error"] as? String, "invalid_arguments", "table_index is CSV only")
    }

    /// The App Store app's offer names PDF, HTML and CSV and none of the formats it does not make.
    func testTheStoreOfferNamesOnlyPlaysFormats() {
        for prompt in [DocumentCreationPrompts.storeOffer, DocumentCreationPrompts.storeInStep] {
            XCTAssertTrue(prompt.contains("PDF") && prompt.contains("HTML") && prompt.contains("CSV"))
            XCTAssertTrue(prompt.contains("apostrophe"), "the CSV formula protection is disclosed, as Play")
            for word in ["docx", "xlsx", "pptx", "zip", "wav", "word", "excel", "powerpoint"] {
                XCTAssertFalse(prompt.lowercased().contains(word), word)
            }
            let formats = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("{") }
                .compactMap { try? DocumentCreationCommand.parse($0).format }
            XCTAssertEqual(formats, [.pdf, .csv])
        }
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
