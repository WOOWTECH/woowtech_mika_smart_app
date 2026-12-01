import Foundation
import XCTest
@testable import AssistantPersistence

final class NativeWorkspaceProfileJSONTests: XCTestCase {
    func testDecodedDuplicateKeysUseExactUnicodeBytes() throws {
        let distinct = Data("{\"é\":1,\"e\\u0301\":2}".utf8)
        guard case .object(let fields) = try NativeWorkspaceProfileJSON.parse(distinct, maximumBytes: 100) else { return XCTFail("expected object") }
        XCTAssertEqual(fields.count, 2)
        XCTAssertNotNil(fields[Data([0xc3, 0xa9])])
        XCTAssertNotNil(fields[Data([0x65, 0xcc, 0x81])])
        for text in ["{\"a\":1,\"\\u0061\":2}", "{\"nested\":{\"a\":1,\"a\":2}}", "{\"😀\":1,\"\\ud83d\\ude00\":2}"] {
            XCTAssertThrowsError(try NativeWorkspaceProfileJSON.parse(Data(text.utf8), maximumBytes: 256))
        }
    }

    func testStrictUTF8SurrogatesNumbersAndDepth() throws {
        for raw in [Data([0xef, 0xbb, 0xbf, 0x7b, 0x7d]), Data([0x22, 0xc3, 0x28, 0x22]),
                    Data([0x22, 0xc0, 0xaf, 0x22]), Data("\"\\ud800\"".utf8),
                    Data("\"\\ud800\\u0041\"".utf8), Data("\"\\udc00\"".utf8), Data("{\"x\":1,}".utf8)] {
            XCTAssertThrowsError(try NativeWorkspaceProfileJSON.parse(raw, maximumBytes: 256))
        }
        let quotedBOM = Data([0x22, 0xef, 0xbb, 0xbf, 0x61, 0x22])
        guard case .string(let bomString) = try NativeWorkspaceProfileJSON.parse(quotedBOM, maximumBytes: 16),
              case .string(let nonBMP) = try NativeWorkspaceProfileJSON.parse(Data("\"\\ud83d\\ude00\"".utf8), maximumBytes: 32) else {
            return XCTFail("expected strings")
        }
        XCTAssertEqual(Data(bomString.utf8), Data([0xef, 0xbb, 0xbf, 0x61]))
        XCTAssertEqual(Data(nonBMP.utf8), Data([0xf0, 0x9f, 0x98, 0x80]))
        for number in ["-0", "-1", "1.0", "1e0", "01", "9007199254740992"] {
            XCTAssertThrowsError(try NativeWorkspaceProfileJSON.parse(Data(number.utf8), maximumBytes: 256))
        }
        XCTAssertNoThrow(try NativeWorkspaceProfileJSON.parse(Data("9007199254740991".utf8), maximumBytes: 16))
        XCTAssertThrowsError(try NativeWorkspaceProfileJSON.parse(Data("9007199254740991".utf8), maximumBytes: 15))
        let within = String(repeating: "[", count: 16) + "0" + String(repeating: "]", count: 16)
        let over = String(repeating: "[", count: 17) + "0" + String(repeating: "]", count: 17)
        XCTAssertNoThrow(try NativeWorkspaceProfileJSON.parse(Data(within.utf8), maximumBytes: 100))
        XCTAssertThrowsError(try NativeWorkspaceProfileJSON.parse(Data(over.utf8), maximumBytes: 100))
    }

    func testCanonicalHTTPSOriginRejectsURLReinterpretation() {
        for origin in ["https://fixture.invalid", "https://fixture.invalid:0", "https://fixture.invalid:8443",
                       "https://host_name.invalid", "https://192.168.1.10", "https://[::]",
                       "https://[2001:db8::1]", "https://[::ffff:7f00:1]"] {
            XCTAssertTrue(NativeWorkspaceSignedProfile.canonicalHTTPSOrigin(origin), origin)
        }
        for origin in ["http://fixture.invalid", "https://Fixture.invalid", "https://fixture.invalid/",
                       "https://fixture.invalid:443", "https://fixture.invalid:0444", "https://fixture.invalid:",
                       "https://user@fixture.invalid", "https://%66ixture.invalid", "https://127.1",
                       "https://0x7f000001", "https://0177.0.0.1", "https://127.0.0.1.",
                       "https://host.0x12", "https://[::ffff:127.0.0.1]", "https://[2001:0db8::1]",
                       "https://fixture.invalid?x=1",
                       "https://fixture.invalid#fragment"] {
            XCTAssertFalse(NativeWorkspaceSignedProfile.canonicalHTTPSOrigin(origin), origin)
        }
    }

    func testCanonicalHTTPSOriginRejectsInvalidALabel() {
        // A Foundation URL round-trip alone may not validate IDNA A-labels.
        XCTAssertFalse(NativeWorkspaceSignedProfile.canonicalHTTPSOrigin("https://xn--a.invalid"))
    }
}
