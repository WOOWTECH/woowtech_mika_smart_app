import CryptoKit
import Foundation

/// License texts bundled with this build; never downloaded or derived from a remote page.
struct AppThirdPartyNotices: Decodable {
    struct Component: Decodable, Identifiable {
        let id: String
        let name: String
        let version: String
        let revision: String
        let source: String
        let license: String
        let sha256: String
        let text: String
    }

    let schema: Int
    let components: [Component]
    static let maximumBytes = 128 * 1024
    static let resourceSHA256 = "fa1a3054aaa68a2729906791c1f555843d82c1ff4f320dc45e9828604aa8486f"

    enum Failure: Error { case missing, invalid }

    static func bundled(in bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "ThirdPartyNotices", withExtension: "json"),
              let file = try? FileHandle(forReadingFrom: url) else { throw Failure.missing }
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maximumBytes + 1) else { throw Failure.invalid }
        return try load(data)
    }

    static func load(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes, digest(data) == resourceSHA256,
              let catalog = try? JSONDecoder().decode(Self.self, from: data), catalog.schema == 1,
              catalog.components.map(\.id) == ["firebase-ios-sdk", "googleutilities", "googledatatransport", "promises", "nanopb"],
              catalog.components.allSatisfy({
                  !$0.text.isEmpty && $0.text.utf8.count <= 64 * 1024
                      && digest(Data($0.text.utf8)) == $0.sha256
              }) else { throw Failure.invalid }
        return catalog
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Keep a readable notice available if the other independent resource fails.
struct AppLicensePageState {
    let mika: (license: String, notice: String)?
    let thirdParty: [AppThirdPartyNotices.Component]?

    static func load(mika: () throws -> (license: String, notice: String),
                     thirdParty: () throws -> [AppThirdPartyNotices.Component]) -> Self {
        Self(mika: try? mika(), thirdParty: try? thirdParty())
    }
}
