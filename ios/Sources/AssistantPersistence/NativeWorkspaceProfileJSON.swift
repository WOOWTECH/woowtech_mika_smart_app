import Foundation

/// Raw signed-profile JSON only: preserve decoded key bytes without Unicode normalization.
indirect enum NativeWorkspaceProfileJSONValue {
    case object([Data: NativeWorkspaceProfileJSONValue])
    case array([NativeWorkspaceProfileJSONValue])
    case string(String)
    case number(UInt64)
    case bool(Bool)
    case null
}

struct NativeWorkspaceProfileJSON {
    enum Failure: Error { case invalid }
    private static let maxInteger: UInt64 = 9_007_199_254_740_991
    private let bytes: [UInt8]
    private var offset = 0

    static func parse(_ data: Data, maximumBytes: Int) throws -> NativeWorkspaceProfileJSONValue {
        guard !data.isEmpty, data.count <= maximumBytes,
              String(decoding: data, as: UTF8.self).utf8.elementsEqual(data) else { throw Failure.invalid }
        var parser = NativeWorkspaceProfileJSON(bytes: Array(data))
        let value = try parser.value(depth: 0)
        parser.whitespace()
        guard parser.offset == parser.bytes.count else { throw Failure.invalid }
        return value
    }

    private mutating func whitespace() {
        while offset < bytes.count && [0x20, 0x09, 0x0a, 0x0d].contains(bytes[offset]) { offset += 1 }
    }

    private mutating func consume(_ expected: UInt8) throws {
        guard offset < bytes.count, bytes[offset] == expected else { throw Failure.invalid }
        offset += 1
    }

    private mutating func value(depth: Int) throws -> NativeWorkspaceProfileJSONValue {
        guard depth <= 16 else { throw Failure.invalid }
        whitespace()
        guard offset < bytes.count else { throw Failure.invalid }
        switch bytes[offset] {
        case 0x7b:
            offset += 1; whitespace()
            var result: [Data: NativeWorkspaceProfileJSONValue] = [:]
            if offset < bytes.count, bytes[offset] == 0x7d { offset += 1; return .object(result) }
            while true {
                whitespace()
                let key = Data(try string().utf8)
                guard result[key] == nil else { throw Failure.invalid }
                whitespace(); try consume(0x3a)
                result[key] = try value(depth: depth + 1)
                whitespace()
                guard offset < bytes.count else { throw Failure.invalid }
                if bytes[offset] == 0x7d { offset += 1; return .object(result) }
                try consume(0x2c)
            }
        case 0x5b:
            offset += 1; whitespace()
            var result: [NativeWorkspaceProfileJSONValue] = []
            if offset < bytes.count, bytes[offset] == 0x5d { offset += 1; return .array(result) }
            while true {
                result.append(try value(depth: depth + 1)); whitespace()
                guard offset < bytes.count else { throw Failure.invalid }
                if bytes[offset] == 0x5d { offset += 1; return .array(result) }
                try consume(0x2c)
            }
        case 0x22: return .string(try string())
        case 0x74: try literal("true"); return .bool(true)
        case 0x66: try literal("false"); return .bool(false)
        case 0x6e: try literal("null"); return .null
        case 0x30...0x39:
            let start = offset
            var number: UInt64 = 0
            while offset < bytes.count, (0x30...0x39).contains(bytes[offset]) {
                let digit = UInt64(bytes[offset] - 0x30)
                guard number <= (Self.maxInteger - digit) / 10 else { throw Failure.invalid }
                number = number * 10 + digit; offset += 1
            }
            guard offset - start == 1 || bytes[start] != 0x30 else { throw Failure.invalid }
            return .number(number)
        default: throw Failure.invalid
        }
    }

    private mutating func literal(_ text: String) throws {
        for byte in text.utf8 { try consume(byte) }
    }

    private mutating func hex4() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard offset < bytes.count else { throw Failure.invalid }
            let byte = bytes[offset]; offset += 1
            let digit: UInt32
            switch byte {
            case 48...57: digit = UInt32(byte - 48)
            case 65...70: digit = UInt32(byte - 65 + 10)
            case 97...102: digit = UInt32(byte - 97 + 10)
            default: throw Failure.invalid
            }
            value = value * 16 + digit
        }
        return value
    }

    private mutating func string() throws -> String {
        try consume(0x22)
        var output = [UInt8]()
        while offset < bytes.count {
            let byte = bytes[offset]; offset += 1
            if byte == 0x22 {
                let result = String(decoding: output, as: UTF8.self)
                guard result.utf8.elementsEqual(output) else { throw Failure.invalid }
                return result
            }
            guard byte >= 0x20 else { throw Failure.invalid }
            if byte != 0x5c { output.append(byte); continue }
            guard offset < bytes.count else { throw Failure.invalid }
            let escaped = bytes[offset]; offset += 1
            switch escaped {
            case 0x22, 0x5c, 0x2f: output.append(escaped)
            case 0x62: output.append(0x08)
            case 0x66: output.append(0x0c)
            case 0x6e: output.append(0x0a)
            case 0x72: output.append(0x0d)
            case 0x74: output.append(0x09)
            case 0x75:
                var scalar = try hex4()
                if (0xd800...0xdbff).contains(scalar) {
                    try consume(0x5c); try consume(0x75)
                    let low = try hex4()
                    guard (0xdc00...0xdfff).contains(low) else { throw Failure.invalid }
                    scalar = 0x10000 + ((scalar - 0xd800) << 10) + (low - 0xdc00)
                } else if (0xdc00...0xdfff).contains(scalar) { throw Failure.invalid }
                guard let unicode = UnicodeScalar(scalar) else { throw Failure.invalid }
                output.append(contentsOf: String(unicode).utf8)
            default: throw Failure.invalid
            }
        }
        throw Failure.invalid
    }
}
