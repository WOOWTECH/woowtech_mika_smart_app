#if os(iOS) && canImport(XCTest)
import XCTest
import UIKit
import WebKit
import AssistantBrowser
import AssistantPersistence
@testable import WoowAssistant

/// F1 (Play SiteLooks) in the App: the names kept in their own encrypted vault, the workspace's
/// faces following what BrowserSiteLooks holds, and icons kept at most 128 pixels square as Play's
/// onIcon does. No page is loaded and nothing goes to the network.
final class BrowserSiteLooksIntegrationTests: XCTestCase {
    private final class Keys: LearningKeyStore {
        enum Failure: Error { case unavailable }
        var failRead = false
        var values: [String: Data] = [:]
        func read(id: String) throws -> Data? {
            if failRead { throw Failure.unavailable }
            return values[id]
        }
        func insert(_ key: Data, id: String) throws { values[id] = key }
        func remove(id: String) throws { values.removeValue(forKey: id) }
        func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
    }
    private let keys = Keys()
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("woow-site-looks-" + UUID().uuidString, isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func looks() -> BrowserSiteLooks {
        BrowserSiteLooks(directory: root, store: BrowserSiteLookVault(folder: root, keys: keys))
    }

    func testNamesAreKeptEncryptedAndReadBack() throws {
        let first = looks()
        first.named(host: "www.shop.example.com", name: "購物商城", rank: BrowserSiteNames.rankDeclared)
        first.iconSaved("shop.example.com")
        XCTAssertEqual(looks().entries, first.entries, "Read back from the vault")
        XCTAssertEqual(looks().face("m.example.com").name, "購物商城")
        let vault = try Data(contentsOf: root.appendingPathComponent("sites.vault"))
        let text = String(decoding: vault, as: UTF8.self)
        XCTAssertFalse(text.contains("example"), "Hosts are not plain text on disk")
        XCTAssertFalse(text.contains("購物"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("browser_sites.json").path),
                       "The App does not write Play's plain file")
    }

    func testAnUnreadableVaultIsNeitherShownNorReplaced() throws {
        let first = looks()
        first.named(host: "example.com", name: "示例", rank: BrowserSiteNames.rankDeclared)
        let file = root.appendingPathComponent("sites.vault")
        let before = try Data(contentsOf: file)
        keys.failRead = true
        let locked = looks()
        XCTAssertEqual(locked.entries, [:])
        locked.named(host: "other.com", name: "別的", rank: BrowserSiteNames.rankDeclared)
        XCTAssertEqual(try Data(contentsOf: file), before, "Names that could not be read are never overwritten")
        keys.failRead = false
        XCTAssertEqual(looks().face("example.com").name, "示例")
    }

    @MainActor func testWorkspaceFacesFollowTheSiteLooks() async throws {
        let workspace = BrowserWorkspace(dataStore: .nonPersistent(),
                                         vault: EncryptedLearningFile(url: root.appendingPathComponent("library.vault"), keys: keys))
        let page = URL(string: "https://shop.example.com/item")!
        XCTAssertEqual(workspace.siteFace("shop.example.com").name, "example")
        XCTAssertEqual(workspace.siteName(page), "example")
        XCTAssertEqual(workspace.siteFace("shop.example.com").color, BrowserSiteTiles.color("shop.example.com"))
        workspace.siteLooks.named(host: "example.com", name: "示例商城", rank: BrowserSiteNames.rankDeclared)
        for _ in 0..<50 where workspace.siteLookEntries.isEmpty { await Task.yield() }
        XCTAssertEqual(workspace.siteName(page), "示例商城", "Another subdomain knows the website's name")
        XCTAssertEqual(workspace.siteFace("example.com").initial, "示")
        XCTAssertEqual(workspace.siteName(URL(string: "about:blank")!), "about:blank")
    }

    func testIconsAreKeptAtMost128PixelsSquare() throws {
        func png(_ width: Int, _ height: Int) -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
                UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        func size(_ data: Data?) throws -> CGSize {
            let image = try XCTUnwrap(data.flatMap(UIImage.init(data:))?.cgImage)
            return CGSize(width: image.width, height: image.height)
        }
        XCTAssertEqual(try size(BrowserSiteIconDownload.scaled(png(300, 200))), CGSize(width: 128, height: 128))
        XCTAssertEqual(try size(BrowserSiteIconDownload.scaled(png(32, 24))), CGSize(width: 32, height: 32))
        XCTAssertNil(BrowserSiteIconDownload.scaled(png(12, 12)), "Below 16 pixels is not kept")
        XCTAssertNil(BrowserSiteIconDownload.scaled(Data("not an image".utf8)))
    }
}
#endif
