import Foundation

/// Content-Disposition is untrusted metadata, never a filesystem path.
public enum NativeWorkspaceDownloadFilename {
    public static func parse(_ header: String?) -> String {
        guard let header, header.utf8.count <= 2048,
              !header.unicodeScalars.contains(where: { ($0.value < 32 && $0.value != 9) || (127...159).contains($0.value) }),
              let fields = tokenize(Array(header.utf8)),
              ["attachment", "inline"].contains(fields.disposition.lowercased()) else { return "download" }
        if let parameter = fields.parameters["filename*"] {
            guard !parameter.quoted else { return "download" }
            let encoded = parameter.value
            guard let first = encoded.firstIndex(of: "'"),
                  encoded[..<first].lowercased() == "utf-8" else { return "download" }
            let afterFirst = encoded.index(after: first)
            guard let second = encoded[afterFirst...].firstIndex(of: "'") else { return "download" }
            let language = encoded[afterFirst..<second]
            guard language.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return "download" }
            let value = String(encoded[encoded.index(after: second)...])
            guard validExtended(value), let decoded = value.removingPercentEncoding else { return "download" }
            return safe(decoded) ? decoded : "download"
        }
        guard let name = fields.parameters["filename"]?.value, safe(name) else { return "download" }
        return name
    }

    private struct Parameter { let value: String; let quoted: Bool }
    private struct Fields {
        let disposition: String
        let parameters: [String: Parameter]
    }

    /// Consume the entire header. Empty segments, duplicate keys, invalid
    /// tokens and dangling quoted strings are refused, including after filename.
    private static func tokenize(_ bytes: [UInt8]) -> Fields? {
        var index = 0, parameters: [String: Parameter] = [:]
        func skipWhitespace() { while index < bytes.count && (bytes[index] == 32 || bytes[index] == 9) { index += 1 } }
        func token() -> String? {
            let start = index
            while index < bytes.count && isToken(bytes[index]) { index += 1 }
            guard index > start else { return nil }
            return String(bytes: bytes[start..<index], encoding: .utf8)
        }
        skipWhitespace()
        guard let disposition = token() else { return nil }
        skipWhitespace()
        while index < bytes.count {
            guard bytes[index] == 59 else { return nil }
            index += 1; skipWhitespace()
            guard let name = token() else { return nil }
            let key = name.lowercased()
            guard parameters[key] == nil else { return nil }
            skipWhitespace()
            guard index < bytes.count && bytes[index] == 61 else { return nil }
            index += 1; skipWhitespace()
            let value: String, quoted: Bool
            if index < bytes.count && bytes[index] == 34 {
                quoted = true
                index += 1
                var decoded: [UInt8] = [], closed = false
                while index < bytes.count {
                    let byte = bytes[index]; index += 1
                    if byte == 34 { closed = true; break }
                    if byte == 92 {
                        guard index < bytes.count else { return nil }
                        decoded.append(bytes[index]); index += 1
                    } else {
                        guard byte >= 32 && byte != 127 else { return nil }
                        decoded.append(byte)
                    }
                }
                guard closed, let string = String(bytes: decoded, encoding: .utf8) else { return nil }
                value = string
            } else {
                quoted = false
                guard let string = token() else { return nil }
                value = string
            }
            parameters[key] = Parameter(value: value, quoted: quoted)
            skipWhitespace()
        }
        return Fields(disposition: disposition, parameters: parameters)
    }

    private static func safe(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        if bytes.count >= 2 && ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0])) && bytes[1] == 58 { return false }
        return !value.isEmpty && bytes.count <= 255 && value != "." && value != ".." &&
        value.trimmingCharacters(in: .whitespacesAndNewlines) == value &&
        !value.unicodeScalars.contains {
            $0.value < 32 || (127...159).contains($0.value) || $0.value == 0x061c || $0.value == 0x200e || $0.value == 0x200f ||
            (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value) || $0.value == 47 || $0.value == 92
        }
    }
    private static func isToken(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
        "!#$%&'*+-.^_`|~".utf8.contains(byte)
    }
    private static func validExtended(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 37 {
                guard index + 2 < bytes.count, isHex(bytes[index + 1]), isHex(bytes[index + 2]) else { return false }
                index += 3
            } else {
                guard (65...90).contains(bytes[index]) || (97...122).contains(bytes[index]) || (48...57).contains(bytes[index]) ||
                        "!#$&+-.^_`|~".utf8.contains(bytes[index]) else { return false }
                index += 1
            }
        }
        return true
    }
    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }
}
