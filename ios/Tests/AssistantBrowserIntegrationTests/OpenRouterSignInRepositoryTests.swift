import AssistantModels
import XCTest
@testable import WoowAssistant

/// 用 OpenRouter 帳號登入 through the App's own ModelSettingsRepository (Android ProviderStore
/// connectOpenRouter and signOutOpenRouter) and the words and names Settings › 模型 shows for it.
/// An isolated defaults suite and an in-memory Keychain with dummy keys only: nothing reaches
/// OpenRouter, and no personal setting or Keychain item is read.
@MainActor final class OpenRouterSignInRepositoryTests: XCTestCase {
    private final class Keychain: ModelCredentialStoring {
        var values: [String: String] = [:]
        func read(account: String) throws -> String? { values[account] }
        func insert(_ key: String, account: String) throws { values[account] = key }
        func remove(account: String) throws { values.removeValue(forKey: account) }
        func removeAll() throws { values = [:] }
        func allAccounts() throws -> Set<String>? { Set(values.keys) }
    }

    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func repository() throws -> (ModelSettingsRepository, Keychain) {
        let suite = "woow.openrouter-sign-in.test." + UUID().uuidString
        suites.append(suite)
        let keychain = Keychain()
        return (ModelSettingsRepository(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), credentials: keychain), keychain)
    }

    func testASignInIsItsOwnProviderBesideATypedKeyAndSigningOutKeepsIt() throws {
        let (repository, keychain) = try repository()
        let typed = try repository.addProvider(name: "OpenRouter", baseURL: OpenRouterSignIn.apiBase.absoluteString, sessionHeader: nil,
                                               keyRequired: true, key: "typed-key-not-a-key", model: "typed/model", tested: true,
                                               consentedAt: Date())
        let provider = try repository.connectOpenRouter(key: " sk-or-fixture-1 ", models: [ListedModel(id: "a/model", tools: true)])
        XCTAssertNotEqual(provider.id, typed.providerID, "a sign-in is another provider than a typed key (Android: both stay)")
        XCTAssertEqual(provider.signIn, .openRouter)
        let account = try XCTUnwrap(provider.credentialAccount)
        XCTAssertEqual(keychain.values[account.uuidString], "sk-or-fixture-1")
        XCTAssertEqual(try repository.storedKey(forProvider: provider.id), "sk-or-fixture-1", "its calls use the key as a typed one's")
        XCTAssertEqual(try repository.storedKey(forProvider: typed.providerID), "typed-key-not-a-key")
        let document = try XCTUnwrap(try repository.document())
        XCTAssertEqual(document.providers.count, 2)
        XCTAssertEqual(repository.providersWithKeys(in: document), [typed.providerID, provider.id])

        try repository.signOutOpenRouter(providerID: provider.id)
        XCTAssertNil(keychain.values[account.uuidString], "the key on this device is gone")
        let signedOut = try XCTUnwrap(try repository.document()?.provider(id: provider.id))
        XCTAssertEqual(signedOut.credentialAccount, account, "never a provider without a key")
        XCTAssertEqual(signedOut.models?.map(\.id), ["a/model"], "the models stay")
        XCTAssertThrowsError(try repository.storedKey(forProvider: provider.id)) {
            guard let error = $0 as? ModelSettingsError, case .missingKey = error else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(repository.providersWithKeys(in: try XCTUnwrap(try repository.document())), [typed.providerID])
        try repository.signOutOpenRouter(providerID: typed.providerID)
        XCTAssertEqual(try repository.storedKey(forProvider: typed.providerID), "typed-key-not-a-key", "a typed key is never signed out")

        let again = try repository.connectOpenRouter(key: "sk-or-fixture-2", models: nil)
        XCTAssertEqual(again.id, provider.id)
        XCTAssertEqual(again.credentialAccount, account, "the same item again")
        XCTAssertEqual(keychain.values[account.uuidString], "sk-or-fixture-2")
        XCTAssertEqual(again.models?.map(\.id), ["a/model"], "no list this time keeps the one before")
        XCTAssertEqual(try repository.document()?.providers.count, 2)
    }

    func testAMainModelOnItFindsItsKeyMissingWhileSignedOutAndBackAfterSigningIn() throws {
        let (repository, keychain) = try repository()
        let provider = try repository.connectOpenRouter(key: "sk-or-fixture-1", models: [ListedModel(id: "a/model", tools: true)])
        let main = try repository.chooseMain(ModelRef(providerID: provider.id, model: "a/model"), typed: false, verified: false,
                                             consentedAt: Date())
        XCTAssertEqual(try repository.key(for: main), "sk-or-fixture-1")
        try repository.signOutOpenRouter(providerID: provider.id)
        XCTAssertThrowsError(try repository.key(for: main), "missing, never sent without one") {
            guard let error = $0 as? ModelSettingsError, case .missingKey = error else { return XCTFail("\($0)") }
        }
        _ = try repository.connectOpenRouter(key: "sk-or-fixture-2", models: nil)
        XCTAssertEqual(try repository.key(for: main), "sk-or-fixture-2", "the main model's record still holds")
        XCTAssertEqual(try repository.load()?.providerID, provider.id)
        XCTAssertFalse(try repository.removeProvider(id: provider.id))
        XCTAssertTrue(keychain.values.isEmpty, "deleting the provider deletes its key, as on Android")
    }

    func testFailuresAreWordedAsAccountSignInsAndItsNameSaysSignedIn() {
        func text(_ reason: OpenRouterSignInFailure, _ code: String? = nil) -> AppText {
            ModelAccountSignIn.failureText(.openRouter, OpenRouterSignInError(reason, code: code))
        }
        XCTAssertEqual(text(.denied, "access_denied"), .accountFailDenied)
        XCTAssertEqual(text(.expired, "http_403"), .accountFailExpired)
        XCTAssertEqual(text(.timedOut), .accountFailTimedOut)
        XCTAssertEqual(text(.rejected, "http_400"), .accountFailRejected(code: "http_400"))
        XCTAssertEqual(text(.network, "http_503"), .accountFailNetwork)
        XCTAssertEqual(ModelAccountSignIn.failureText(.openRouter, ModelSettingsError.unavailableKeychain), .accountFailNetwork)

        let signedIn = ModelProvider(name: "OpenRouter", baseURL: OpenRouterSignIn.apiBase, credentialAccount: UUID(), signIn: .openRouter)
        let typed = ModelProvider(name: "OpenRouter", baseURL: OpenRouterSignIn.apiBase, credentialAccount: UUID())
        let chatGPT = ModelProvider(name: "ChatGPT", kind: .chatGPTAccount, baseURL: ChatGPTSignIn.apiBase, credentialAccount: UUID())
        XCTAssertEqual(signedIn.shownName(AppLocalizer(language: .traditionalChinese)), "OpenRouter（帳號登入）")
        XCTAssertEqual(signedIn.shownName(AppLocalizer(language: .english)), "OpenRouter (signed in)")
        XCTAssertEqual(typed.shownName(AppLocalizer(language: .traditionalChinese)), "OpenRouter")
        XCTAssertEqual(ModelSignInTarget(provider: signedIn), .openRouter)
        XCTAssertNil(ModelSignInTarget(provider: typed))
        XCTAssertEqual(ModelSignInTarget(provider: chatGPT), .chatGPT)
        XCTAssertTrue(signedIn.usesSignIn)
        XCTAssertTrue(chatGPT.usesSignIn)
        XCTAssertFalse(typed.usesSignIn)
        XCTAssertEqual(ModelSignInTarget.openRouter.managePage, OpenRouterSignIn.keysPage)
        XCTAssertEqual(ModelSignInTarget.openRouter.keyPreset, "OpenRouter")
        XCTAssertNil(ModelSignInTarget.chatGPT.keyPreset)
        XCTAssertEqual(ModelSignInTarget.offeredSignIns.last, .openRouter, "Android's order: ChatGPT, xAI, OpenRouter")
        XCTAssertTrue(ModelSignInTarget.offeredSignIns.contains(.openRouter), "in both apps (owner, 11/29)")
    }
}
