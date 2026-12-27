import Foundation

/// Play's create_document (0.1.37-play.10: DocumentToolDefinition.kt, Document.kt, SandboxTools.createDocument),
/// the App Store app's file tool (D8): a title and literal sections, never markup, made into HTML, PDF or CSV.
/// The parsing, the messages, the file name, the HTML and the CSV are Play's; the PDF is drawn by the App's
/// renderer from `report(language:)`. The Bot app's file_create (markdown, Office files) is DocumentCreationCommand.
public struct PlayDocument: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        /// heading, paragraph, bulletList, orderedList or table.
        public let type: String
        public let text: String
        public let level: Int
        public let items: [String]
        public let columns: [String]
        public let rows: [[String]]

        init(type: String, text: String = "", level: Int = 1, items: [String] = [], columns: [String] = [],
             rows: [[String]] = []) {
            self.type = type; self.text = text; self.level = level
            self.items = items; self.columns = columns; self.rows = rows
        }
    }

    public let title: String
    public let sections: [Section]
}

/// Why create_document made no file, in Play's words.
public enum CreateDocumentError: Error, Equatable, Sendable {
    /// Play's ArgError: read by the model as "field: message" under invalid_arguments.
    case argument(field: String, message: String)
    /// Play's file_too_large.
    case fileTooLarge(String)
}

/// Play's bounds (DocumentToolDefinition.kt, Document.kt, DocumentPdf.kt, SandboxTools.createDocument).
public enum CreateDocumentLimits {
    public static let maximumDocumentCharacters = 250_000
    public static let maximumTitleCharacters = 200
    public static let maximumSections = 200
    public static let maximumListItems = 1_000
    public static let maximumColumns = 12
    public static let maximumRows = 1_000
    public static let maximumTableIndex = 199
    public static let maximumPDFPages = 200
    public static let maximumOutputBytes = 20 * 1_048_576
    /// A whole reply holding one command; Play bounds the document itself, not the call.
    public static let maximumCommandBytes = 1_048_576
}

/// One create_document command: {"action":"create_document","arguments":{"format","document","tableIndex"}}.
public struct CreateDocumentCommand: Equatable, Sendable {
    public static let action = "create_document"
    /// Play's format enum.
    public static let formats: Set<DocumentCreationFormat> = [.html, .pdf, .csv]
    /// Play's arguments in Play's order (the tool's properties); Play also allows and ignores reason.
    static let arguments = ["format", "document", "tableIndex"]

    public let format: DocumentCreationFormat
    public let document: PlayDocument
    /// CSV only; Play reads it only when the format is csv.
    public let tableIndex: Int?

    /// Play's Document.fileName: the title is the file's name.
    public var fileName: String { document.fileName(format: format.rawValue) }

    /// A reply that asks for create_document: one JSON object with the action and its arguments.
    public static func isCommand(_ text: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: Data(DocumentCreationCommand.unfenced(text).utf8)) as? [String: Any]
        else { return false }
        return Set(object.keys) == ["action", "arguments"] && object["action"] as? String == action
            && object["arguments"] is [String: Any]
    }

    public static func parse(_ text: String) throws -> CreateDocumentCommand {
        let body = DocumentCreationCommand.unfenced(text)
        guard isCommand(body) else { throw CreateDocumentError.argument(field: "arguments", message: "must be a JSON object") }
        guard body.utf8.count <= CreateDocumentLimits.maximumCommandBytes,
              let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let arguments = object["arguments"] as? [String: Any] else {
            throw CreateDocumentError.argument(field: "document", message: "Document exceeds 250000 characters")
        }
        // Play's Args: an unknown argument, then a missing one.
        if let unknown = arguments.keys.sorted().first(where: { !self.arguments.contains($0) && $0 != "reason" }) {
            throw CreateDocumentError.argument(field: unknown,
                message: "unknown argument for create_document; allowed: " + self.arguments.joined(separator: ", ") + ".")
        }
        for key in ["format", "document"] where arguments[key] == nil || arguments[key] is NSNull {
            throw CreateDocumentError.argument(field: key, message: "required")
        }
        let raw = try string(arguments["format"], field: "format")
        guard let format = DocumentCreationFormat(rawValue: raw), formats.contains(format) else {
            throw CreateDocumentError.argument(field: "format", message: "Expected html, pdf or csv")
        }
        guard let document = arguments["document"] as? [String: Any] else {
            throw CreateDocumentError.argument(field: "document", message: "Expected document object")
        }
        let parsed: PlayDocument
        do { parsed = try PlayDocument.parse(document) }
        catch let error as PlayDocument.Invalid { throw CreateDocumentError.argument(field: "document", message: error.message) }
        var tableIndex: Int?
        if format == .csv {
            tableIndex = try integer(arguments["tableIndex"], field: "tableIndex", 0...CreateDocumentLimits.maximumTableIndex)
        }
        return CreateDocumentCommand(format: format, document: parsed, tableIndex: tableIndex)
    }

    /// Play's Args.str with its default minimum of one non-blank character.
    private static func string(_ value: Any?, field: String) throws -> String {
        if value is [Any] || value is [String: Any] { throw CreateDocumentError.argument(field: field, message: "must be a scalar") }
        guard let text = value as? String else { throw CreateDocumentError.argument(field: field, message: "must be a string") }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CreateDocumentError.argument(field: field, message: "must not be blank")
        }
        return text
    }

    /// Play's Args.int: a number, or text that reads as one; nil when missing or null.
    private static func integer(_ value: Any?, field: String, _ range: ClosedRange<Int>) throws -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if value is [Any] || value is [String: Any] { throw CreateDocumentError.argument(field: field, message: "must be a scalar") }
        let number: Double?
        if let text = value as? String {
            number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            number = n.doubleValue
        } else {
            number = nil
        }
        guard let d = number, d.isFinite else { throw CreateDocumentError.argument(field: field, message: "must be a number") }
        guard d == d.rounded(.down) else { throw CreateDocumentError.argument(field: field, message: "must be an integer") }
        guard d >= Double(range.lowerBound), d <= Double(range.upperBound) else {
            throw CreateDocumentError.argument(field: field, message: "must be between \(range.lowerBound) and \(range.upperBound)")
        }
        return Int(d)
    }
}

extension PlayDocument {
    /// Play's IllegalArgumentException message from Document.parse and Document.csv.
    struct Invalid: Error { let message: String }

    private static func require(_ condition: Bool, _ message: String = "Failed requirement.") throws {
        if !condition { throw Invalid(message: message) }
    }

    /// Play's Document.parse, check for check and message for message.
    static func parse(_ object: [String: Any]) throws -> PlayDocument {
        let serialized = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self).utf16.count } ?? Int.max
        try require(serialized <= CreateDocumentLimits.maximumDocumentCharacters, "Document exceeds 250000 characters")
        func text(_ value: Any?) throws -> String {
            guard let string = value as? String else { throw Invalid(message: "Expected text") }
            return string
        }
        func list(_ value: Any?) throws -> [String] {
            guard let array = value as? [Any] else { throw Invalid(message: "Expected array of text") }
            return try array.map { try text($0) }
        }
        try require(Set(object.keys).isSubset(of: ["title", "sections"]), "Unknown document field")
        let title = try text(object["title"])
        try require(!title.isPlayBlank && title.utf16.count <= CreateDocumentLimits.maximumTitleCharacters,
                    "Title must contain 1-200 characters")
        guard let values = object["sections"] as? [Any] else { throw Invalid(message: "Expected sections") }
        let sections: [Section] = try values.map { value in
            guard let s = value as? [String: Any] else { throw Invalid(message: "Expected section object") }
            let type = try text(s["type"])
            let allowed: Set<String>
            switch type {
            case "heading": allowed = ["type", "text", "level"]
            case "paragraph": allowed = ["type", "text"]
            case "bulletList", "orderedList": allowed = ["type", "items"]
            case "table": allowed = ["type", "columns", "rows"]
            default: allowed = []
            }
            try require(Set(s.keys).isSubset(of: allowed), "Unknown or misplaced section field")
            var level = 1
            if let given = s["level"] {
                // A JSON integer, never text or a boolean.
                guard let n = given as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
                      n.doubleValue == n.doubleValue.rounded(), (1.0...6.0).contains(n.doubleValue) else {
                    throw Invalid(message: "Invalid heading level")
                }
                level = n.intValue
            }
            switch type {
            case "heading", "paragraph":
                return Section(type: type, text: try text(s["text"]), level: type == "heading" ? level : 1)
            case "bulletList", "orderedList":
                let items = try list(s["items"])
                try require((1...CreateDocumentLimits.maximumListItems).contains(items.count))
                return Section(type: type, items: items)
            case "table":
                let columns = try list(s["columns"])
                try require((1...CreateDocumentLimits.maximumColumns).contains(columns.count), "Table requires 1-12 columns")
                guard let rawRows = s["rows"] as? [Any] else { throw Invalid(message: "Expected rows") }
                let rows = try rawRows.map { try list($0) }
                try require(rows.count <= CreateDocumentLimits.maximumRows && rows.allSatisfy { $0.count == columns.count },
                            "Invalid table dimensions")
                return Section(type: type, columns: columns, rows: rows)
            default:
                throw Invalid(message: "Unsupported section: \(type)")
            }
        }
        try require((1...CreateDocumentLimits.maximumSections).contains(sections.count)
                    && sections.contains { !$0.text.isPlayBlank || !$0.items.isEmpty || !$0.columns.isEmpty },
                    "Document is empty or too long")
        return PlayDocument(title: title, sections: sections)
    }

    /// Play's Document.fileName: control, format, private-use and unassigned characters and \ / : * ? " < > | become
    /// _, spaces and dots are trimmed, at most 80 UTF-16 units without a split surrogate pair, else "document".
    public func fileName(format: String) -> String {
        let reserved = CharacterSet(charactersIn: "\\/:*?\"<>|")
        var replaced = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .unassigned, .surrogate: replaced.append("_")
            default: replaced.append(reserved.contains(scalar) ? "_" : scalar)
            }
        }
        var scalars = Array(replaced)
        while let first = scalars.first, first == " " || first == "." { scalars.removeFirst() }
        while let last = scalars.last, last == " " || last == "." { scalars.removeLast() }
        var kept = String.UnicodeScalarView(), units = 0
        for scalar in scalars {
            let width = scalar.utf16.count
            if units + width > 80 { break }
            kept.append(scalar)
            units += width
        }
        let base = String(kept)
        return (base.isPlayBlank ? "document" : base) + "." + format
    }

    /// Play's Document.html, character for character: every text escaped, no markup, a CSP that loads nothing.
    public func html() -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        var out = "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\"><title>\(esc(title))</title><style>body{font-family:sans-serif;margin:24px;line-height:1.6;overflow-wrap:anywhere}p,li,td,th{white-space:pre-wrap}table{border-collapse:collapse;width:100%;table-layout:fixed}td,th{border:1px solid #999;padding:6px;text-align:left}thead{display:table-header-group}</style></head><body><h1>\(esc(title))</h1>"
        for s in sections {
            switch s.type {
            case "heading": out += "<h\(s.level)>\(esc(s.text))</h\(s.level)>"
            case "paragraph": out += "<p>\(esc(s.text))</p>"
            case "bulletList", "orderedList":
                let tag = s.type == "bulletList" ? "ul" : "ol"
                out += "<\(tag)>" + s.items.map { "<li>\(esc($0))</li>" }.joined() + "</\(tag)>"
            case "table":
                out += "<table><thead><tr>" + s.columns.map { "<th>\(esc($0))</th>" }.joined() + "</tr></thead><tbody>"
                for row in s.rows { out += "<tr>" + row.map { "<td>\(esc($0))</td>" }.joined() + "</tr>" }
                out += "</tbody></table>"
            default: break
            }
        }
        return out + "</body></html>"
    }

    /// Play's Document.csv: one table, a UTF-8 BOM, CRLF, every field quoted, an apostrophe before = + - @ (after
    /// leading whitespace) or a leading tab, CR or LF. `tableIndex` is required when there are several tables.
    func csv(tableIndex: Int?) throws -> String {
        let tables = sections.filter { $0.type == "table" }
        try Self.require(!tables.isEmpty, "No table available")
        try Self.require(tableIndex != nil || tables.count == 1, "Multiple tables: select a zero-based tableIndex")
        let index = tableIndex ?? 0
        guard tables.indices.contains(index) else { throw Invalid(message: "Invalid tableIndex") }
        let table = tables[index]
        func cell(_ raw: String) -> String {
            let first = raw.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
            let risky = first.map { "=+-@".unicodeScalars.contains($0) } == true
                || raw.unicodeScalars.first.map { "\t\r\n".unicodeScalars.contains($0) } == true
            let safe = risky ? "'" + raw : raw
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return "\u{FEFF}" + ([table.columns] + table.rows).map { $0.map(cell).joined(separator: ",") + "\r\n" }.joined()
    }

    /// The document for the App's PDF renderer, which draws only text: the same title and sections. The renderer
    /// refuses blank text, a table without rows and control characters, all of which Play draws as nothing; here
    /// blank text gains a zero-width space, a table without rows gets one empty row, and a C0 control or DEL is
    /// drawn as a space (in the title, any control or format character).
    public func report(language: String) throws -> DocumentReport {
        let invisible = "\u{200B}"
        func clean(_ text: String) -> String {
            let scalars = text.unicodeScalars.map { scalar -> Unicode.Scalar in
                (scalar.value < 32 && scalar != "\t" && scalar != "\n" && scalar != "\r") || scalar.value == 127 ? " " : scalar
            }
            let cleaned = String(String.UnicodeScalarView(scalars))
            return cleaned.documentIsBlank ? cleaned + invisible : cleaned
        }
        var heading = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) {
                if scalar.properties.generalCategory == .control { heading.append(" ") }
            } else {
                heading.append(scalar)
            }
        }
        let reportTitle = String(heading).documentIsBlank ? "document" : String(heading)
        let converted: [DocumentSection] = try sections.map { s in
            switch s.type {
            case "heading": return .heading(level: s.level, text: clean(s.text))
            case "paragraph": return .paragraph(text: clean(s.text))
            case "bulletList", "orderedList": return .list(items: s.items.map(clean), ordered: s.type == "orderedList")
            default:
                let rows = s.rows.isEmpty ? [s.columns.map { _ in invisible }] : s.rows.map { $0.map(clean) }
                return .table(try DocumentTable(columns: s.columns.map(clean), rows: rows))
            }
        }
        return try DocumentReport(title: reportTitle, language: language, sections: converted)
    }
}

public enum CreateDocument {
    /// The file's bytes, as Play's SandboxTools.createDocument. `pdf` draws the report (the App's renderer).
    public static func make(_ command: CreateDocumentCommand, language: String,
                            pdf: (DocumentReport) throws -> Data) throws -> Data {
        let data: Data
        do {
            switch command.format {
            case .html: data = Data(command.document.html().utf8)
            case .csv: data = Data(try command.document.csv(tableIndex: command.tableIndex).utf8)
            default: data = try pdf(try command.document.report(language: language))
            }
        } catch let error as PlayDocument.Invalid {
            throw CreateDocumentError.argument(field: "document", message: error.message)
        } catch let error as DocumentError {
            throw CreateDocumentError.argument(field: "document", message: error == .outputTooLarge
                ? "Document exceeds 20 MB" : "The PDF could not be laid out; make the document simpler or shorter")
        }
        guard data.count <= CreateDocumentLimits.maximumOutputBytes else { throw CreateDocumentError.fileTooLarge("Document exceeds 20 MB") }
        return data
    }

    /// What the model reads when no file was made: Play's invalid_arguments and file_too_large.
    public static func failed(_ error: Error) -> String {
        switch error as? CreateDocumentError {
        case .argument(let field, let message)?: return DocumentCreationResult.failed("invalid_arguments", field + ": " + message)
        case .fileTooLarge(let message)?: return DocumentCreationResult.failed("file_too_large", message)
        case nil: return DocumentCreationResult.failed("failed", "No file was made: the file could not be made on this device.")
        }
    }
}

extension String {
    /// Kotlin's isBlank.
    var isPlayBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
