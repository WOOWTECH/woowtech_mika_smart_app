import Foundation

/// 用 OpenRouter 帳號登入 the way the Android build signs in (core/oauth/OpenRouterAuth.kt, woow.33):
/// OpenRouter's own OAuth PKCE for third-party apps. The authorize page opens in the browser; once
/// the person approves, the browser comes back to the loopback listener with a `code`, which with the
/// verifier buys an API key of the person's own (`POST /api/v1/auth/keys`). That key is an ordinary
/// OpenRouter key: the provider it is saved to lists models and calls chat/completions at `apiBase`,
/// like one with a typed key.
///
/// The key never reaches a log or a screen; an error carries only its reason and an HTTP status or
/// the callback's error code, never the key, the code or the verifier.
public enum OpenRouterSignIn {
    public static let authURL = URL(string: "https://openrouter.ai/auth")!
    public static let keysURL = URL(string: "https://openrouter.ai/api/v1/auth/keys")!
    /// Where the key's calls go, as with the OpenRouter preset.
    public static let apiBase = URL(string: "https://openrouter.ai/api/v1")!
    /// Where the person deletes the key on OpenRouter.
    public static let keysPage = URL(string: "https://openrouter.ai/settings/keys")!
    /// The key's name prefilled on the authorize page (the person may change it), by which they find
    /// it on the Keys page: the App's English name, as Android's Brand.name.
    public static let keyLabel = ChatGPTSignIn.appName
    /// OpenRouter takes a loopback callback on any port when it is written `localhost`; the listener
    /// still binds 127.0.0.1 only (Android CALLBACK_HOST).
    public static let callbackHost = "localhost"
    /// How long a sign-in waits for the browser, and for the exchange after the callback.
    public static let timeout: TimeInterval = 300
    public static let finishTimeout: TimeInterval = 20
}

/// Why an OpenRouter sign-in did not finish (Android AccountSignInFailure as OpenRouterAuth raises
/// it); the screen words each one as for the xAI sign-in. `.expired`: the code or the verifier was
/// refused, or the code is older than its ten minutes.
public enum OpenRouterSignInFailure: String, Sendable {
    case denied, expired, timedOut, rejected, network
}

public struct OpenRouterSignInError: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: OpenRouterSignInFailure
    /// `http_<status>`, the callback's error code or what was missing (not a secret), when known.
    public let code: String?

    public init(_ reason: OpenRouterSignInFailure, code: String? = nil) { self.reason = reason; self.code = code }

    public var description: String { code.map { reason.rawValue + ": " + $0 } ?? reason.rawValue }
}

/// One authorization's random values (Android OpenRouterAttempt): new for every sign-in, never
/// stored. `callbackURL` is this attempt's address on the loopback listener.
public struct OpenRouterSignInAttempt: Equatable, Sendable {
    public let state: String
    public let verifier: String
    public let callbackURL: String
    public var challenge: String { PKCE.challenge(verifier) }

    public init(state: String, verifier: String, callbackURL: String) {
        self.state = state; self.verifier = verifier; self.callbackURL = callbackURL
    }

    /// Like Android Pkce: 24 random bytes for the state, 32 for the verifier (43 characters).
    public static func make(callbackURL: String) -> Self {
        Self(state: PKCE.randomString(bytes: 24), verifier: PKCE.randomString(bytes: 32), callbackURL: callbackURL)
    }
}

// MARK: - Authorize URL, callback and the key exchange

extension OpenRouterSignIn {
    /// The authorize page: the callback, the S256 challenge, the key's name and the state, encoded
    /// as OkHttp's addQueryParameter does (ChatGPTSignIn.formEncode).
    public static func authorizeURL(_ attempt: OpenRouterSignInAttempt, authURL: URL = authURL) -> URL {
        let items = [("callback_url", attempt.callbackURL), ("code_challenge", attempt.challenge),
                     ("code_challenge_method", "S256"), ("key_label", keyLabel), ("state", attempt.state)]
        return URL(string: authURL.absoluteString + "?" + ChatGPTSignIn.formEncode(items))!
    }

    /// Whether the listener takes this callback (Android accepts): one with this attempt's state; one
    /// without a state only when it carries an error and no code (OpenRouter leaves the state out
    /// when the person declines). Any other is another attempt's: it gets 400 and the wait goes on.
    public static func accepts(_ params: [String: String], attempt: OpenRouterSignInAttempt) -> Bool {
        if let state = params["state"] { return state == attempt.state }
        return (params["code"] ?? "").isEmpty && !(params["error"] ?? "").isEmpty
    }

    /// The code of an accepted callback; none means the person did not approve (or the page said
    /// why, whose code is kept, at most 40 characters).
    public static func readCallback(_ params: [String: String], attempt: OpenRouterSignInAttempt) throws -> String {
        let state = params["state"]
        if let state, state != attempt.state { throw OpenRouterSignInError(.rejected, code: "state") }
        guard let code = params["code"], !code.isEmpty else {
            throw OpenRouterSignInError(.denied, code: params["error"].map { String($0.prefix(40)) } ?? "no_code")
        }
        guard state != nil else { throw OpenRouterSignInError(.rejected, code: "state") }
        return code
    }

    /// `POST /api/v1/auth/keys` with the code and the verifier as JSON.
    public static func exchangeRequest(code: String, attempt: OpenRouterSignInAttempt, keysURL: URL = keysURL) -> URLRequest {
        var request = URLRequest(url: keysURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: String] = ["code": code, "code_verifier": attempt.verifier, "code_challenge_method": "S256"]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return request
    }

    /// Reads the exchange's answer like Android: 403 is a wrong or expired code, 429 and 5xx a busy
    /// or failing service, any other refusal is rejected with its status; only the status is kept,
    /// never the body. The key must be one word: it goes into an Authorization header.
    public static func key(status: Int, body: Data) throws -> String {
        switch status {
        case 200: break
        case 403: throw OpenRouterSignInError(.expired, code: "http_403")
        case 429, 500...599: throw OpenRouterSignInError(.network, code: "http_\(status)")
        default: throw OpenRouterSignInError(.rejected, code: "http_\(status)")
        }
        let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard let key = (root?["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              !key.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) })
        else { throw OpenRouterSignInError(.rejected, code: "no_key") }
        return key
    }
}

// MARK: - The provider it saves

extension ModelProvidersDocument {
    /// The provider an OpenRouter sign-in saved (Android openRouterAccount); there is one at most.
    public var openRouterAccount: ModelProvider? { providers.first { $0.signIn == .openRouter } }

    /// Android connectOpenRouter through ProviderStore.connect: the key an OpenRouter sign-in bought
    /// makes an ordinary OpenAI-compatible provider at OpenRouter's address, named as the preset and
    /// marked as signed in, beside an OpenRouter provider with a typed key if there is one (that one
    /// is never touched). Signing in again updates it with the models just listed (nil keeps the
    /// previous list) and keeps its Keychain account, which the caller writes the new key into in
    /// place. A new provider's key goes in under `newAccount`. Choosing a main model is left to the
    /// caller, after the consent.
    public func connectingOpenRouter(models: [ListedModel]?, newProviderID: UUID = UUID(),
                                     newAccount: UUID = UUID()) throws -> ModelAccountConnection {
        var next = self
        let listed = models.map { Array($0.prefix(Self.maximumListedModels)) }
        if var provider = openRouterAccount, let index = next.providers.firstIndex(where: { $0.id == provider.id }) {
            let isNew = provider.credentialAccount == nil
            let account = provider.credentialAccount ?? newAccount
            if let listed { provider.models = listed }
            provider.credentialAccount = account
            provider.savedUntested = false
            next.providers[index] = provider
            try next.validate()
            return ModelAccountConnection(document: next, provider: provider, account: account, isNew: isNew)
        }
        guard providers.count < Self.maximumProviders else { throw ModelProvidersError.tooManyProviders }
        let preset = ModelProviderPresets.preset(at: OpenRouterSignIn.apiBase)
        let provider = ModelProvider(id: newProviderID, name: preset?.name ?? "OpenRouter", kind: .openAICompatible,
                                     baseURL: OpenRouterSignIn.apiBase, credentialAccount: newAccount, models: listed,
                                     sessionHeader: preset?.sessionHeader, signIn: .openRouter)
        next.providers.append(provider)
        try next.validate()
        return ModelAccountConnection(document: next, provider: provider, account: newAccount, isNew: true)
    }
}

// MARK: - Talking to OpenRouter

/// The authorize page and the key exchange at one address (Android OpenRouterAuth). Requests go
/// through AccountHTTP, which follows no redirect, so the code never reaches another host.
public final class OpenRouterAuthClient: Sendable {
    public let authURL: URL
    public let keysURL: URL
    private let http: any AccountHTTP

    public init(http: any AccountHTTP = URLSessionAccountHTTP.shared, authURL: URL = OpenRouterSignIn.authURL,
                keysURL: URL = OpenRouterSignIn.keysURL) {
        self.http = http; self.authURL = authURL; self.keysURL = keysURL
    }

    public func authorizeURL(_ attempt: OpenRouterSignInAttempt) -> URL {
        OpenRouterSignIn.authorizeURL(attempt, authURL: authURL)
    }

    /// The code and the verifier buy the key. Only cancellation throws something else than an
    /// OpenRouterSignInError.
    public func exchange(code: String, attempt: OpenRouterSignInAttempt) async throws -> String {
        let answer: (status: Int, body: Data)
        do { answer = try await http.send(OpenRouterSignIn.exchangeRequest(code: code, attempt: attempt, keysURL: keysURL)) }
        catch {
            try Task.checkCancellation()
            throw OpenRouterSignInError(.network, code: "http")
        }
        return try OpenRouterSignIn.key(status: answer.status, body: answer.body)
    }
}

// MARK: - The whole sign-in

extension OpenRouterSignIn {
    /// One sign-in (Android signInWithOpenRouter). The listener is open already: the screen owns it so
    /// it can listen again after iOS took the socket away from a suspended App. Opens the authorize
    /// page with a `localhost` callback, waits for the callback, then exchanges the code (at most
    /// `finishTimeout`) before `page` answers the browser (nil: signed in). Returns the key.
    public static func signIn(auth: OpenRouterAuthClient, server: LoopbackCallbackServer,
                              openBrowser: @Sendable (URL) async -> Void,
                              page: @escaping @Sendable (OpenRouterSignInError?) -> String,
                              timeout: TimeInterval = OpenRouterSignIn.timeout,
                              finishTimeout: TimeInterval = OpenRouterSignIn.finishTimeout) async throws -> String {
        let attempt = OpenRouterSignInAttempt.make(callbackURL: server.redirectURI(host: callbackHost))
        let outcome = Outcome()
        async let callback = server.waitForCallback(timeout: timeout, accept: { accepts($0, attempt: attempt) }) { params in
            let result: Result<String, OpenRouterSignInError>
            do {
                result = .success(try await ChatGPTSignIn.withDeadline(finishTimeout) {
                    let code = try readCallback(params, attempt: attempt)
                    return try await auth.exchange(code: code, attempt: attempt)
                })
            } catch let error as OpenRouterSignInError {
                result = .failure(error)
            } catch is ChatGPTSignIn.DeadlineExceeded {
                result = .failure(OpenRouterSignInError(.network, code: "timeout"))
            } catch {
                result = .failure(OpenRouterSignInError(.network))
            }
            outcome.set(result)
            if case .failure(let error) = result { return page(error) }
            return page(nil)
        }
        await openBrowser(auth.authorizeURL(attempt))
        guard await callback != nil, let result = outcome.get() else {
            try Task.checkCancellation()
            throw OpenRouterSignInError(.timedOut)
        }
        return try result.get()
    }

    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<String, OpenRouterSignInError>?
        func set(_ value: Result<String, OpenRouterSignInError>) { lock.lock(); result = value; lock.unlock() }
        func get() -> Result<String, OpenRouterSignInError>? {
            lock.lock()
            defer { lock.unlock() }
            return result
        }
    }
}
