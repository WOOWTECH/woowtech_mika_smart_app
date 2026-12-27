import XCTest
import AssistantBrowser
import AssistantDocuments
import AssistantSkills
@testable import WoowAssistant

/// The App's host tools as the App Store app runs them to match Play 0.1.37-play.10 (owner 12/27,
/// docs/play-parity-20261227/platform-diff.md): without Office files the file tool is Play's create_document itself
/// (D8, D9: format, document.sections, tableIndex; PDF, HTML and CSV; the title names the file; literal text), while
/// the Bot app keeps file_create; and Play's settings_list and settings_set exist only while 允許渥屋助理改自己的設定
/// is on (B4e). The chat routing of the settings tools is checked in ChatStreamingChecks.settingsToolsFollowTheSwitch.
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
        let data = try JSONSerialization.data(withJSONObject: ["action": "create_document", "arguments": arguments])
        return String(decoding: data, as: UTF8.self)
    }

    private func document(_ title: String, _ sections: [[String: Any]]) -> [String: Any] {
        ["title": title, "sections": sections]
    }

    private func make(_ arguments: [String: Any], _ files: ChatCreatedFileStore, earlier: [String: URL] = [:],
                      language: String = "zh-Hant") async throws -> (ChatFileToolOutcome, [String: Any]) {
        let outcome = await ChatFileCreation.make(try command(arguments), earlier: earlier, language: language,
                                                  store: files, officeFiles: false)
        return (outcome, try result(outcome))
    }

    private func result(_ outcome: ChatFileToolOutcome) throws -> [String: Any] {
        let text: String
        switch outcome {
        case .created(_, let result), .failed(let result): text = result
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
    }

    // MARK: create_document without Office files (D8, D9)

    func testWithoutOfficeFilesTheToolIsPlaysCreateDocument() {
        let storeTool = ChatFileCreation.tool(store: store(), officeFiles: false)
        XCTAssertEqual(storeTool.name, "create_document")
        XCTAssertEqual(storeTool.offer, DocumentCreationPrompts.storeOffer)
        XCTAssertEqual(storeTool.inStep, DocumentCreationPrompts.storeInStep)
        XCTAssertEqual(ChatFileCreation.storeFormats, [.pdf, .html, .csv], "Play's create_document enum")
        let createDocument = #"{"action":"create_document","arguments":{"format":"pdf","document":{"title":"t","sections":[{"type":"paragraph","text":"x"}]}}}"#
        let fileCreate = #"{"action":"file_create","arguments":{"format":"pdf","file_name":"t","markdown":"x"}}"#
        XCTAssertTrue(storeTool.accepts(createDocument))
        XCTAssertFalse(storeTool.accepts(fileCreate), "the App Store app has no file_create")
        XCTAssertFalse(storeTool.accepts(#"{"action":"create_document","arguments":{},"arguments":{}}"#), "a repeated top-level key")

        let office = ChatFileCreation.tool(store: store(), officeFiles: true)
        XCTAssertEqual(office.name, "file_create", "the Bot app keeps file_create")
        XCTAssertEqual(office.offer, DocumentCreationPrompts.offer)
        XCTAssertEqual(office.inStep, DocumentCreationPrompts.inStep)
        XCTAssertTrue(office.accepts(fileCreate))
        XCTAssertFalse(office.accepts(createDocument))
        XCTAssertTrue(ChatSession.chatSkillToolNames(memoryOn: false).isSuperset(of: ["file_create", "create_document"]))
    }

    /// Another format is Play's invalid_arguments, and a file_create command gets no file; nothing is written.
    func testAnotherFormatOrFileCreateIsRefusedWithoutOfficeFiles() async throws {
        let files = store()
        for format in ["docx", "xlsx", "pptx", "zip", "wav", "PDF"] {
            let (outcome, object) = try await make(["format": format, "document": document("t", [["type": "paragraph", "text": "x"]])], files)
            guard case .failed = outcome else { return XCTFail("a file was made: " + format) }
            XCTAssertEqual(object["error"] as? String, "invalid_arguments", format)
            XCTAssertEqual(object["message"] as? String, "format: Expected html, pdf or csv", format)
        }
        let commands = [
            #"{"action":"file_create","arguments":{"format":"pdf","file_name":"report","markdown":"Hello"}}"#,
            #"{"action":"file_create","arguments":{"format":"docx","file_name":"report","markdown":"Hello"}}"#,
        ]
        for command in commands {
            let outcome = await ChatFileCreation.make(command, earlier: [:], language: "zh-Hant", store: files, officeFiles: false)
            guard case .failed = outcome else { return XCTFail("a file was made: " + command) }
            let object = try result(outcome)
            XCTAssertEqual(object["error"] as? String, "unsupported_tool", command)
            XCTAssertEqual(object["recoverable"] as? Bool, false, command)
            XCTAssertTrue((object["message"] as? String ?? "").contains("create_document"), command)
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertTrue(left.filter { !$0.hasPrefix(".") }.isEmpty, "nothing was written: \(left)")
    }

    /// Play's Args and Document.parse, message for message, under invalid_arguments.
    func testPlaysArgumentChecksAndMessages() async throws {
        let files = store()
        let paragraph: [String: Any] = ["type": "paragraph", "text": "x"]
        // One case per statement, so that the type checker reads each on its own.
        var cases: [([String: Any], String)] = []
        cases.append((["format": "pdf", "document": document("t", [paragraph]), "file_name": "a"],
                    "file_name: unknown argument for create_document; allowed: format, document, tableIndex."))
        cases.append((["document": document("t", [paragraph])], "format: required"))
        cases.append((["format": "pdf"], "document: required"))
        cases.append((["format": 1, "document": document("t", [paragraph])], "format: must be a string"))
        cases.append((["format": "pdf", "document": "text"], "document: Expected document object"))
        cases.append((["format": "pdf", "document": ["title": "t", "sections": [paragraph], "author": "a"]], "document: Unknown document field"))
        cases.append((["format": "pdf", "document": document(" ", [paragraph])], "document: Title must contain 1-200 characters"))
        cases.append((["format": "pdf", "document": document(String(repeating: "長", count: 201), [paragraph])],
                    "document: Title must contain 1-200 characters"))
        cases.append((["format": "pdf", "document": ["title": "t"]], "document: Expected sections"))
        cases.append((["format": "pdf", "document": document("t", [["type": "paragraph", "text": "x", "level": 2]])],
                    "document: Unknown or misplaced section field"))
        cases.append((["format": "pdf", "document": document("t", [["type": "heading", "text": "x", "level": 7]])], "document: Invalid heading level"))
        cases.append((["format": "pdf", "document": document("t", [["type": "heading", "text": "x", "level": "2"]])], "document: Invalid heading level"))
        cases.append((["format": "pdf", "document": document("t", [["type": "image"]])], "document: Unknown or misplaced section field"))
        cases.append((["format": "pdf", "document": document("t", [["type": "paragraph", "text": 3]])], "document: Expected text"))
        cases.append((["format": "pdf", "document": document("t", [["type": "bulletList", "items": [String]()]])], "document: Failed requirement."))
        cases.append((["format": "pdf", "document": document("t", [["type": "table", "columns": (0..<13).map { "c\($0)" }, "rows": [[String]]()]])],
                    "document: Table requires 1-12 columns"))
        cases.append((["format": "pdf", "document": document("t", [["type": "table", "columns": ["a", "b"], "rows": [["1"]]]])],
                    "document: Invalid table dimensions"))
        cases.append((["format": "pdf", "document": document("t", [["type": "paragraph", "text": "  "]])], "document: Document is empty or too long"))
        cases.append((["format": "pdf", "document": document("t", (0..<201).map { _ in paragraph })], "document: Document is empty or too long"))
        cases.append((["format": "pdf", "document": document("t", [["type": "paragraph", "text": String(repeating: "x", count: 250_000)]])],
                    "document: Document exceeds 250000 characters"))
        for (arguments, message) in cases {
            let (outcome, object) = try await make(arguments, files)
            guard case .failed = outcome else { XCTFail("a file was made: " + message); continue }
            XCTAssertEqual(object["error"] as? String, "invalid_arguments", message)
            XCTAssertEqual(object["message"] as? String, message)
            XCTAssertEqual(object["recoverable"] as? Bool, true, message)
        }
        // reason is allowed and ignored, as every Play tool's.
        let (allowed, _) = try await make(["format": "html", "document": document("t", [paragraph]), "reason": "asked"], files)
        guard case .created = allowed else { return XCTFail("reason was refused: \(allowed)") }
    }

    /// D8: the title is the file's name (Play's Document.fileName), and HTML is Play's own page: literal text, ** and
    /// all, under a CSP that loads nothing.
    func testHTMLIsPlaysLiteralPageNamedByTheTitle() async throws {
        let files = store()
        let (outcome, object) = try await make(["format": "html", "document": document("季度/報告: <草稿>?", [
            ["type": "heading", "text": "**摘要**", "level": 2],
            ["type": "paragraph", "text": "<script>alert(1)</script> & \"引號\" *斜體*"],
            ["type": "orderedList", "items": ["一", ""]],
            ["type": "table", "columns": ["品名", "公式"], "rows": [["蘋果", "=1+1"]]],
        ])], files)
        guard case .created(let page, _) = outcome else { return XCTFail("no HTML: \(object)") }
        XCTAssertEqual(page.name, "季度_報告_ _草稿__.html")
        XCTAssertEqual(object["file_name"] as? String, page.name)
        XCTAssertEqual(page.format, "html")
        XCTAssertNil(object["notice"], "only CSV carries the notice")
        let text = try String(contentsOf: page.url, encoding: .utf8)
        XCTAssertEqual(text, "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\">"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">"
            + "<title>季度/報告: &lt;草稿&gt;?</title><style>body{font-family:sans-serif;margin:24px;line-height:1.6;overflow-wrap:anywhere}"
            + "p,li,td,th{white-space:pre-wrap}table{border-collapse:collapse;width:100%;table-layout:fixed}"
            + "td,th{border:1px solid #999;padding:6px;text-align:left}thead{display:table-header-group}</style></head><body>"
            + "<h1>季度/報告: &lt;草稿&gt;?</h1><h2>**摘要**</h2>"
            + "<p>&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;引號&quot; *斜體*</p><ol><li>一</li><li></li></ol>"
            + "<table><thead><tr><th>品名</th><th>公式</th></tr></thead><tbody><tr><td>蘋果</td><td>=1+1</td></tr></tbody></table>"
            + "</body></html>", "Play's Document.html, character for character")
        XCTAssertFalse(text.contains("<strong>"), "no markup is drawn")

        // The same title again gets a number, as Play's createNumbered.
        let (again, _) = try await make(["format": "html", "document": document("季度/報告: <草稿>?", [["type": "paragraph", "text": "x"]])],
                                        files, earlier: [page.name: page.url])
        guard case .created(let second, _) = again else { return XCTFail("no second HTML") }
        XCTAssertEqual(second.name, "季度_報告_ _草稿__ (2).html")
    }

    /// D8: CSV is Play's Document.csv: one table, a BOM, CRLF, every field quoted, formulas behind an apostrophe,
    /// Play's notice; none is refused, several need tableIndex, and the index must exist.
    func testCSVFollowsPlay() async throws {
        let files = store()
        let first: [String: Any] = ["type": "table", "columns": ["品名", "公式"], "rows": [["蘋果", "=1+1"], ["\"引號\"", " -5"], ["", "@x"]]]
        let second: [String: Any] = ["type": "table", "columns": ["b", "z"], "rows": [["2", "w"]]]
        let (one, object) = try await make(["format": "csv", "document": document("清單", [["type": "paragraph", "text": "說明"], first])], files)
        guard case .created(let table, _) = one else { return XCTFail("no CSV: \(object)") }
        XCTAssertEqual(table.name, "清單.csv")
        XCTAssertEqual(table.format, "csv")
        XCTAssertEqual(String(decoding: try Data(contentsOf: table.url), as: UTF8.self),
                       "\u{FEFF}\"品名\",\"公式\"\r\n\"蘋果\",\"'=1+1\"\r\n\"\"\"引號\"\"\",\"' -5\"\r\n\"\",\"'@x\"\r\n")
        XCTAssertEqual(object["notice"] as? String, DocumentCreationResult.csvNotice)
        XCTAssertEqual(DocumentCreationResult.csvNotice,
                       "UTF-8 BOM; formula-like fields are prefixed with an apostrophe. Spreadsheet software may convert dates or leading zeros.")

        let none = try await make(["format": "csv", "document": document("t", [["type": "paragraph", "text": "x"]])], files)
        XCTAssertEqual(none.1["message"] as? String, "document: No table available")
        let two = document("t", [first, second])
        let ambiguous = try await make(["format": "csv", "document": two], files)
        XCTAssertEqual(ambiguous.1["message"] as? String, "document: Multiple tables: select a zero-based tableIndex")
        let outside = try await make(["format": "csv", "document": two, "tableIndex": 2], files)
        XCTAssertEqual(outside.1["message"] as? String, "document: Invalid tableIndex")
        for (bad, message) in [(200, "tableIndex: must be between 0 and 199"), (1.5, "tableIndex: must be an integer"),
                               (true, "tableIndex: must be a number")] as [(Any, String)] {
            let refused = try await make(["format": "csv", "document": two, "tableIndex": bad], files)
            XCTAssertEqual(refused.1["error"] as? String, "invalid_arguments", message)
            XCTAssertEqual(refused.1["message"] as? String, message)
        }
        let picked = try await make(["format": "csv", "document": two, "tableIndex": "1"], files)
        guard case .created(let file, _) = picked.0 else { return XCTFail("no CSV: \(picked.1)") }
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "\u{FEFF}\"b\",\"z\"\r\n\"2\",\"w\"\r\n",
                       "Play reads a number given as text")
        // Play reads tableIndex only for CSV.
        let html = try await make(["format": "html", "document": two, "tableIndex": "x"], files)
        guard case .created = html.0 else { return XCTFail("tableIndex was read for HTML: \(html.1)") }
    }

    /// The PDF draws the literal text through the App's renderer, the title naming the file; Play's blank cells,
    /// blank items and a table without rows still make a file.
    func testPDFIsMadeFromSections() async throws {
        let files = store()
        let (outcome, object) = try await make(["format": "pdf", "document": document("PDF 報告", [
            ["type": "heading", "text": "摘要", "level": 1],
            ["type": "paragraph", "text": "**不是粗體** END_OF_PDF_SAMPLE"],
            ["type": "paragraph", "text": ""],
            ["type": "bulletList", "items": ["一", " "]],
            ["type": "table", "columns": ["項目", ""], "rows": [["合計", ""]]],
            ["type": "table", "columns": ["只有欄名"], "rows": [[String]]()],
        ])], files, language: "en")
        guard case .created(let pdf, _) = outcome else { return XCTFail("no PDF: \(object)") }
        XCTAssertEqual(pdf.name, "PDF 報告.pdf")
        let data = try Data(contentsOf: pdf.url)
        XCTAssertTrue(data.starts(with: Data("%PDF".utf8)))
        XCTAssertNil(object["notice"])
    }

    /// The Bot app (Office files on) keeps file_create as before: markdown into PDF, HTML with **bold** drawn, and Word.
    func testTheBotAppKeepsFileCreate() async throws {
        let files = store()
        func make(_ command: String) async -> ChatFileToolOutcome {
            await ChatFileCreation.make(command, earlier: [:], language: "en", store: files, officeFiles: true)
        }
        let pdf = await make(#"{"action":"file_create","arguments":{"format":"pdf","file_name":"report","markdown":"Hello"}}"#)
        guard case .created(let made, _) = pdf else { return XCTFail("no PDF: \(pdf)") }
        XCTAssertEqual(made.name, "report.pdf")
        let docx = await make(#"{"action":"file_create","arguments":{"format":"docx","file_name":"notes","markdown":"Hello"}}"#)
        guard case .created(let word, _) = docx else { return XCTFail("no docx: \(docx)") }
        XCTAssertEqual(word.name, "notes.docx")
        let html = await make(#"{"action":"file_create","arguments":{"format":"html","file_name":"page","markdown":"**bold**"}}"#)
        guard case .created(let page, _) = html else { return XCTFail("no HTML: \(html)") }
        XCTAssertTrue(try String(contentsOf: page.url, encoding: .utf8).contains("<strong>bold</strong>"))
        let document = await make(#"{"action":"create_document","arguments":{"format":"pdf","document":{"title":"t","sections":[{"type":"paragraph","text":"x"}]}}}"#)
        guard case .failed(let result) = document else { return XCTFail("the Bot app made a create_document file") }
        XCTAssertTrue(result.contains(#""ok":false"#), result)
    }

    /// The App Store app's offer is Play's create_document: its description word for word, examples that parse, and
    /// none of the formats it does not make.
    func testTheStoreOfferIsPlaysCreateDocument() {
        let description = "Generate a local HTML, PDF or CSV document from known source content. Never invent missing source content; ask when source or table selection is ambiguous. document contains title and sections: heading(text, level 1-6), paragraph(text), bulletList/orderedList(items: string[]), table(columns: string[], rows: string[][]). Text is literal, not markup. Max 250000 characters, 200 sections, 12 columns and 1000 rows per table. CSV exports one table, with formula protection (apostrophe prefix); disclose this to the user."
        for prompt in [DocumentCreationPrompts.storeOffer, DocumentCreationPrompts.storeInStep] {
            XCTAssertTrue(prompt.contains(description), "Play's prompts/tools/create_document.md")
            XCTAssertTrue(prompt.contains("CSV only: zero-based index among table sections; required when multiple tables exist."))
            XCTAssertTrue(prompt.contains("create_document") && !prompt.contains("file_create") && !prompt.contains("file_name"))
            for word in ["docx", "xlsx", "pptx", "zip", "wav", "word", "excel", "powerpoint", "markdown", "**"] {
                XCTAssertFalse(prompt.lowercased().contains(word), word)
            }
            let commands = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("{") }.compactMap { try? CreateDocumentCommand.parse($0) }
            XCTAssertEqual(commands.map(\.format), [.pdf, .csv])
            XCTAssertEqual(commands.map(\.fileName), ["Title.pdf", "Stock.csv"])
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
