import Foundation

/// Content-Disposition is untrusted metadata, never a filesystem path.
public enum NativeWorkspaceDownloadFilename {
    public static func parse(_ header: String?) -> String {
        guard let header, header.utf8.count <= 2048,
              !header.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              let fields = fields(header), let disposition = fields.first?.trimmingCharacters(in: .whitespaces),
              ["attachment", "inline"].contains(disposition.lowercased()) else { return "download" }
        var parameters: [String: String] = [:]
        for field in fields.dropFirst() {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return "download" }
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty, key.utf8.allSatisfy({ (97...122).contains($0) || $0 == 42 }),
                  parameters[key] == nil else { return "download" }
            parameters[key] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        if let value = parameters["filename*"] {
            guard value.count >= 7, value.prefix(7).lowercased() == "utf-8''" else { return "download" }
            let encoded = String(value.dropFirst(7))
            guard validExtended(encoded), let decoded = encoded.removingPercentEncoding else { return "download" }
            return safe(decoded) ? decoded : "download"
        }
        guard let value = parameters["filename"] else { return "download" }
        let decoded: String
        if value.hasPrefix("\"") {
            guard value.hasSuffix("\""), value.count >= 2 else { return "download" }
            var result = "", escaping = false
            for character in value.dropFirst().dropLast() {
                if escaping {
                    guard character == "\\" || character == "\"" else { return "download" }
                    result.append(character); escaping = false
                } else if character == "\\" { escaping = true }
                else if character == "\"" { return "download" }
                else { result.append(character) }
            }
            guard !escaping else { return "download" }
            decoded = result
        } else {
            guard !value.isEmpty, value.utf8.allSatisfy(isToken) else { return "download" }
            decoded = value
        }
        return safe(decoded) ? decoded : "download"
    }

    private static func safe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && value != "." && value != ".." &&
        value.trimmingCharacters(in: .whitespacesAndNewlines) == value &&
        !value.unicodeScalars.contains {
            $0.value < 32 || (127...159).contains($0.value) || (0x202a...0x202e).contains($0.value) ||
            (0x2066...0x2069).contains($0.value) || $0.value == 47 || $0.value == 92
        }
    }
    private static func isToken(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
        "!#$&+.^_`|~-".utf8.contains(byte)
    }
    private static func validExtended(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 37 {
                guard index + 2 < bytes.count, isHex(bytes[index + 1]), isHex(bytes[index + 2]) else { return false }
                index += 3
            } else {
                guard isToken(bytes[index]) else { return false }
                index += 1
            }
        }
        return true
    }
    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }
    private static func fields(_ header: String) -> [String]? {
        var result: [String] = [], current = "", quoted = false, escaped = false
        for character in header {
            if escaped { current.append(character); escaped = false; continue }
            if character == "\\" && quoted { current.append(character); escaped = true; continue }
            if character == "\"" { quoted.toggle(); current.append(character); continue }
            if character == ";" && !quoted { result.append(current); current = ""; continue }
            current.append(character)
        }
        guard !quoted, !escaped else { return nil }
        result.append(current)
        return result
    }
}
