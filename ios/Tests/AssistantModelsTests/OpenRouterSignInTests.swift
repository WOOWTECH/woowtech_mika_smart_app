import Network
import XCTest
@testable import AssistantModels

/// 用 OpenRouter 帳號登入 (Android OpenRouterAuth and signInWithOpenRouter), against fakes only: the
/// key exchange goes to `.invalid` hosts on the intercept-all fixture, and the browser coming back is
/// a plain TCP request to the real loopback listener through `localhost`, the name OpenRouter calls
/// back on. Nothing reaches OpenRouter.
final class OpenRouterSignInTests: XCTestCase {
    /// RFC 7636 appendix B.
    private static let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    private static let challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
    private static let attempt = OpenRouterSignInAttempt(state: "st_ate-1", verifier: verifier,
                                                        callbackURL: "http://localhost:4321/auth/callback")

    private func client(_ server: AccountProtocolFixture.Server) -> OpenRouterAuthClient {
        OpenRouterAuthClient(http: AccountProtocolFixture.http(), authURL: server.base.appendingPathComponent("auth"),
                             keysURL: server.base.appendingPathComponent("api/v1/auth/keys"))
    }

    func testEachAttemptHasItsOwnStateAndAnS256Challenge() {
        let first = OpenRouterSignInAttempt.make(callbackURL: "http://localhost:1/auth/callback")
        let second = OpenRouterSignInAttempt.make(callbackURL: "http://localhost:1/auth/callback")
        XCTAssertNotEqual(first.state, second.state)
        XCTAssertNotEqual(first.verifier, second.verifier)
        XCTAssertEqual(first.state.count, 32, "24 random bytes, as Android's Pkce.state")
        XCTAssertEqual(first.verifier.count, 43, "32 random bytes, inside RFC 7636's 43–128")
        XCTAssertNil(first.verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")), "base64url without padding")
        XCTAssertEqual(Self.attempt.challenge, Self.challenge)
    }

    func testTheAuthorizePageNamesTheLocalhostCallbackTheChallengeTheKeyAndTheState() {
        // What OkHttp's addQueryParameter, Android's encoder, makes of the same values (see CheckChatGPTSignIn's goldens).
        XCTAssertEqual(OpenRouterSignIn.authorizeURL(Self.attempt).absoluteString,
                       "https://openrouter.ai/auth?callback_url=http%3A%2F%2Flocalhost%3A4321%2Fauth%2Fcallback"
                       + "&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
                       + "&key_label=woowtech%20agent&state=st_ate-1")
        XCTAssertEqual(OpenRouterSignIn.keyLabel, "woowtech agent", "the name the Keys page shows, as on Android")
        XCTAssertEqual(OpenRouterSignIn.apiBase, ModelProviderPresets.preset(at: OpenRouterSignIn.apiBase)?.baseURL,
                       "the key's calls go where the OpenRouter preset's go")
    }

    func testOnlyThisAttemptsCallbackOrADeclineWithoutStateIsTaken() {
        func takes(_ params: [String: String]) -> Bool { OpenRouterSignIn.accepts(params, attempt: Self.attempt) }
        XCTAssertTrue(takes(["code": "c", "state": "st_ate-1"]))
        XCTAssertFalse(takes(["code": "c", "state": "another"]), "another attempt's callback")
        XCTAssertFalse(takes(["error": "access_denied", "state": "another"]))
        XCTAssertTrue(takes(["error": "access_denied"]), "OpenRouter declines without the state")
        XCTAssertFalse(takes(["code": "c"]), "a code without the state is not this attempt's")
        XCTAssertFalse(takes(["code": "c", "error": "x"]))
        XCTAssertFalse(takes([:]))
        XCTAssertFalse(takes(["error": ""]))
    }

    func testTheCallbackGivesTheCodeOrSaysWhyNot() throws {
        func failure(_ params: [String: String]) -> OpenRouterSignInError? {
            do { _ = try OpenRouterSignIn.readCallback(params, attempt: Self.attempt); return nil }
            catch { return error as? OpenRouterSignInError }
        }
        XCTAssertEqual(try OpenRouterSignIn.readCallback(["code": "c0de", "state": "st_ate-1"], attempt: Self.attempt), "c0de")
        XCTAssertEqual(failure(["error": "access_denied"]), OpenRouterSignInError(.denied, code: "access_denied"))
        XCTAssertEqual(failure(["error": String(repeating: "e", count: 60), "state": "st_ate-1"])?.code?.count, 40,
                       "the page's error code is kept short")
        XCTAssertEqual(failure(["state": "st_ate-1"]), OpenRouterSignInError(.denied, code: "no_code"))
        XCTAssertEqual(failure(["code": "c", "state": "another"]), OpenRouterSignInError(.rejected, code: "state"))
        XCTAssertEqual(failure(["code": "c"]), OpenRouterSignInError(.rejected, code: "state"))
    }

    func testTheExchangeSendsTheCodeAndVerifierAndReadsTheKey() async throws {
        let server = AccountProtocolFixture.register([.json(200, #"{"key":" sk-or-v1-abc ","user_id":"user-1"}"#)])
        let key = try await client(server).exchange(code: "c0de/+=", attempt: Self.attempt)
        XCTAssertEqual(key, "sk-or-v1-abc")
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.path, "/api/v1/auth/keys")
        XCTAssertEqual(request.header("Content-Type"), "application/json")
        XCTAssertEqual(request.header("Accept"), "application/json")
        XCTAssertNil(request.header("Authorization"))
        XCTAssertEqual(request.json as? [String: String],
                       ["code": "c0de/+=", "code_verifier": Self.verifier, "code_challenge_method": "S256"])
    }

    func testRefusedExchangesKeepOnlyTheStatus() async {
        func failure(_ reply: AccountProtocolFixture.Reply) async -> OpenRouterSignInError? {
            let server = AccountProtocolFixture.register([reply])
            do { _ = try await client(server).exchange(code: "c", attempt: Self.attempt); return nil }
            catch { return error as? OpenRouterSignInError }
        }
        let secret = #"{"error":{"message":"secret-detail sk-or-v1-leak"}}"#
        let expired = await failure(.json(403, secret))
        XCTAssertEqual(expired, OpenRouterSignInError(.expired, code: "http_403"))
        XCTAssertFalse(String(describing: expired).contains("secret-detail"), "never the body")
        let refusals = [(400, OpenRouterSignInError(.rejected, code: "http_400")), (401, OpenRouterSignInError(.rejected, code: "http_401")),
                        (409, OpenRouterSignInError(.rejected, code: "http_409")), (429, OpenRouterSignInError(.network, code: "http_429")),
                        (500, OpenRouterSignInError(.network, code: "http_500")), (503, OpenRouterSignInError(.network, code: "http_503"))]
        for (status, expected) in refusals {
            let said = await failure(.json(status, secret))
            XCTAssertEqual(said, expected, "HTTP \(status)")
        }
        for body in [#"{"user_id":"u"}"#, #"{"key":"   "}"#, #"{"key":42}"#, "<html>not json</html>", #"{"key":"sk-or\r\nX-Evil: 1"}"#] {
            let said = await failure(.json(200, body))
            XCTAssertEqual(said, OpenRouterSignInError(.rejected, code: "no_key"), body)
        }
        let unreachable = OpenRouterAuthClient(http: AccountProtocolFixture.http(),
                                               keysURL: URL(string: "https://unregistered-\(UUID().uuidString.lowercased()).invalid/api/v1/auth/keys")!)
        do {
            _ = try await unreachable.exchange(code: "c", attempt: Self.attempt)
            XCTFail("no answer")
        } catch {
            XCTAssertEqual(error as? OpenRouterSignInError, OpenRouterSignInError(.network, code: "http"))
        }
    }

    func testTheListenerAnswersACallbackWrittenWithLocalhost() async throws {
        let server = try await LoopbackCallbackServer.open()
        defer { server.close() }
        let port = server.port
        XCTAssertEqual(server.redirectURI(host: "localhost"), "http://localhost:\(port)/auth/callback")
        XCTAssertEqual(server.redirectURI, "http://127.0.0.1:\(port)/auth/callback", "ChatGPT's stays on 127.0.0.1")
        async let waited = server.waitForCallback(timeout: 10, accept: { $0["state"] == "s" }) { _ in "page" }
        let answer = await Self.browserGet(server.redirectURI(host: "localhost") + "?code=c&state=s")
        XCTAssertEqual(answer?.status, 200, "localhost reaches the listener bound to 127.0.0.1")
        XCTAssertEqual(answer?.body, "page")
        let params = await waited
        XCTAssertEqual(params, ["code": "c", "state": "s"])
    }

    func testAWholeSignInComesBackOnLocalhostAndAnswersTheBrowserAfterTheExchange() async throws {
        let keys = AccountProtocolFixture.register([.json(200, #"{"key":"sk-or-v1-fixture","user_id":"user-1"}"#)])
        let refused = Box<Int?>(nil)
        let run = await signIn(keys) { params in
            // Another attempt's callback first: refused with 400, and the wait goes on.
            refused.value = await Self.browserGet((params["callback_url"] ?? "") + "?code=other&state=another")?.status
            return "code=c0de&state=" + (params["state"] ?? "")
        }
        XCTAssertEqual(try run.result.get(), "sk-or-v1-fixture")
        XCTAssertEqual(refused.value, 400)
        XCTAssertEqual(run.page, "result=ok exchanges=1", "the browser's page comes after the exchange")
        let authorize = run.authorize
        XCTAssertEqual(authorize["callback_url"], "http://localhost:\(run.port)/auth/callback")
        XCTAssertEqual(authorize["code_challenge_method"], "S256")
        XCTAssertEqual(authorize["key_label"], "woowtech agent")
        XCTAssertEqual(authorize["state"]?.count, 32)
        let exchange = try XCTUnwrap(keys.requests.first?.json as? [String: String])
        XCTAssertEqual(exchange["code"], "c0de")
        XCTAssertEqual(exchange["code_verifier"].map(PKCE.challenge), authorize["code_challenge"],
                       "the verifier sent is the one the authorize page's challenge was made from")
        XCTAssertEqual(keys.requests.count, 1)
    }

    func testADeclineAnExpiredCodeAndNoCallbackInTimeSayWhy() async {
        func reason(_ result: Result<String, Error>) -> OpenRouterSignInError? {
            if case .failure(let error) = result { return error as? OpenRouterSignInError }
            return nil
        }
        let untouched = AccountProtocolFixture.register()
        let declined = await signIn(untouched) { _ in "error=access_denied" }
        XCTAssertEqual(reason(declined.result), OpenRouterSignInError(.denied, code: "access_denied"))
        XCTAssertEqual(declined.page, "result=denied exchanges=0", "the browser hears it too, and no exchange is tried")

        let stale = AccountProtocolFixture.register([.json(403, "{}")])
        let expired = await signIn(stale) { params in "code=c&state=" + (params["state"] ?? "") }
        XCTAssertEqual(reason(expired.result), OpenRouterSignInError(.expired, code: "http_403"))
        XCTAssertEqual(expired.page, "result=expired exchanges=1")

        let started = Date()
        let late = await signIn(untouched, timeout: 0.4, answer: nil)
        XCTAssertEqual(reason(late.result), OpenRouterSignInError(.timedOut))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testCancellingEndsTheSignInWithoutAFailure() async throws {
        let server = try await LoopbackCallbackServer.open()
        defer { server.close() }
        let auth = client(AccountProtocolFixture.register())
        let task = Task { try await OpenRouterSignIn.signIn(auth: auth, server: server, openBrowser: { _ in }, page: { _ in "" }, timeout: 30) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let cancelled = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 2)
    }

    // MARK: - The provider a sign-in saves (Android ProviderStore.connectOpenRouter)

    func testASignInSavesItsOwnProviderBesideOneWithATypedKey() throws {
        let typed = ModelProvider(name: "OpenRouter", baseURL: OpenRouterSignIn.apiBase, credentialAccount: UUID(),
                                  models: [ListedModel(id: "typed/model")])
        let document = ModelProvidersDocument(providers: [typed])
        XCTAssertNil(document.openRouterAccount, "a typed key is not a sign-in")
        let id = UUID(), account = UUID()
        let first = try document.connectingOpenRouter(models: [ListedModel(id: "a/model", vision: true, tools: true)],
                                                      newProviderID: id, newAccount: account)
        XCTAssertTrue(first.isNew)
        XCTAssertEqual(first.account, account)
        XCTAssertEqual(first.document.providers.count, 2)
        XCTAssertEqual(first.document.provider(id: typed.id), typed, "the typed-key provider is untouched")
        let saved = try XCTUnwrap(first.document.openRouterAccount)
        XCTAssertEqual(saved, first.provider)
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.name, "OpenRouter")
        XCTAssertEqual(saved.kind, .openAICompatible)
        XCTAssertEqual(saved.baseURL, OpenRouterSignIn.apiBase)
        XCTAssertEqual(saved.signIn, .openRouter)
        XCTAssertEqual(saved.credentialAccount, account)
        XCTAssertNil(saved.sessionHeader)
        XCTAssertEqual(saved.models?.map(\.id), ["a/model"])
        // The add form's same provider is the typed one; a sign-in is another provider.
        XCTAssertEqual(first.document.sameProvider(name: "OpenRouter", baseURL: OpenRouterSignIn.apiBase)?.id, typed.id)
        XCTAssertEqual(first.document.sameProvider(name: "OpenRouter", baseURL: OpenRouterSignIn.apiBase, signIn: .openRouter)?.id, id)
        let decoded = try ModelProvidersDocument.decoded(from: first.document.encoded())
        XCTAssertEqual(decoded, first.document, "the mark survives a save")
        XCTAssertEqual(decoded.openRouterAccount?.id, id)
    }

    func testSigningInAgainUpdatesTheSameProviderAndKeepsItsKeyItem() throws {
        let first = try ModelProvidersDocument().connectingOpenRouter(models: [ListedModel(id: "a/model")])
        let again = try first.document.connectingOpenRouter(models: nil)
        XCTAssertFalse(again.isNew, "the new key goes into the item it always had")
        XCTAssertEqual(again.account, first.account)
        XCTAssertEqual(again.provider.id, first.provider.id)
        XCTAssertEqual(again.document.providers.count, 1)
        XCTAssertEqual(again.provider.models?.map(\.id), ["a/model"], "a list that could not be read keeps the one before")
        let relisted = try again.document.connectingOpenRouter(models: [ListedModel(id: "b/model")])
        XCTAssertEqual(relisted.provider.models?.map(\.id), ["b/model"])
        XCTAssertEqual(relisted.account, first.account)
    }

    func testASignInCountsTowardTheProviderLimit() {
        let full = ModelProvidersDocument(providers: (0..<ModelProvidersDocument.maximumProviders).map { index in
            ModelProvider(name: "Relay \(index)", baseURL: URL(string: "https://relay\(index).example.invalid/v1")!, credentialAccount: UUID())
        })
        XCTAssertThrowsError(try full.connectingOpenRouter(models: nil)) { XCTAssertEqual($0 as? ModelProvidersError, .tooManyProviders) }
    }

    // MARK: - A browser on this device

    /// One sign-in whose browser reads the authorize page and comes back with `answer` (a query;
    /// nil never comes back). The callback page reports the result and how many exchanges were made.
    private func signIn(_ keys: AccountProtocolFixture.Server, timeout: TimeInterval = 10,
                        answer: (@Sendable ([String: String]) async -> String)?)
        async -> (result: Result<String, Error>, page: String?, authorize: [String: String], port: UInt16) {
        guard let server = try? await LoopbackCallbackServer.open() else {
            return (.failure(OpenRouterSignInError(.network, code: "listener")), nil, [:], 0)
        }
        defer { server.close() }
        let authorize = Box<[String: String]>([:])
        let page = Box<String?>(nil)
        let result: Result<String, Error>
        do {
            result = .success(try await OpenRouterSignIn.signIn(
                auth: client(keys), server: server,
                openBrowser: { url in
                    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let params = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
                    authorize.value = params
                    guard let answer else { return }
                    let query = await answer(params)
                    Task { page.value = await Self.browserGet((params["callback_url"] ?? "") + "?" + query)?.body }
                },
                page: { error in "result=\(error?.reason.rawValue ?? "ok") exchanges=\(keys.requests.count)" },
                timeout: timeout, finishTimeout: 5))
        } catch {
            result = .failure(error)
        }
        // The page is out before the sign-in returns; the browser may still be reading it.
        for _ in 0..<50 where answer != nil && page.value == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        return (result, page.value, authorize.value, server.port)
    }

    /// What a browser gets back for `url`, over TCP to the URL's own host name, so `localhost`
    /// resolves as it does for the browser (::1, then 127.0.0.1). Nil when nothing answered in 5 s.
    static func browserGet(_ url: String) async -> (status: Int, body: String)? {
        guard let parts = URLComponents(string: url), let host = parts.host, let number = parts.port,
              let port = NWEndpoint.Port(rawValue: UInt16(number)) else { return nil }
        let target = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "openrouter-sign-in-browser")
        let answer: Data? = await withCheckedContinuation { continuation in
            let finished = Box(false)
            let received = Box(Data())
            @Sendable func finish(_ data: Data?) {
                guard !finished.value else { return }
                finished.value = true
                connection.cancel()
                continuation.resume(returning: data)
            }
            @Sendable func read() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data { received.value = received.value + data }
                    if isComplete || error != nil { finish(received.value) } else { read() }
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let request = "GET \(target) HTTP/1.1\r\nHost: \(host):\(number)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in read() })
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { finish(nil) }
        }
        guard let answer, !answer.isEmpty else { return nil }
        let text = String(decoding: answer, as: UTF8.self)
        let head = text.components(separatedBy: "\r\n\r\n").first ?? ""
        let body = text.range(of: "\r\n\r\n").map { String(text[$0.upperBound...]) } ?? ""
        let status = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.flatMap { Int($0) }
        return status.map { ($0, body) }
    }
}
