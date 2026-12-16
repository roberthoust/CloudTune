//
//  DropboxAuth.swift
//  CloudTune
//
//  Dropbox sign-in without an SDK: OAuth 2 authorization code flow with PKCE (no app secret in the
//  app), "offline" access so a refresh token keeps the connection alive. Tokens live in the Keychain.
//  Scopes are set on the Dropbox app itself: files.metadata.read, files.content.read (read-only).
//

import CryptoKit
import Foundation

enum DropboxConfig {
    /// Public app key from the Dropbox App Console (never the app secret).
    static let appKey = "7iju7u6an6e3rp4"
    static let callbackScheme = "db-\(appKey)"
    /// Must match a Redirect URI registered on the Dropbox app.
    static let redirectURI = "\(callbackScheme)://2/token"
}

/// PKCE pair: the verifier stays in the app; only its SHA-256 challenge goes to the authorize page.
struct PKCE: Equatable {
    let verifier: String
    let challenge: String

    static func make() -> PKCE {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return PKCE(verifier: base64URL(Data(bytes)))
    }

    init(verifier: String) {
        self.verifier = verifier
        challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct DropboxTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var accountID: String?
}

enum DropboxError: LocalizedError {
    case notConnected
    case signInFailed(String)
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Dropbox isn't connected."
        case .signInFailed(let reason): return "Dropbox sign-in failed: \(reason)"
        case .http(let code, let body): return "Dropbox error \(code): \(body)"
        }
    }
}

/// Holds the tokens and refreshes the access token when it's about to expire.
/// An actor, so concurrent requests share one refresh.
actor DropboxTokenStore {
    static let shared = DropboxTokenStore()

    private static let keychainAccount = "tokens"
    private let keychainService: String
    private var tokens: DropboxTokens?
    private var refreshing: Task<DropboxTokens, Error>?
    private let session: URLSession

    /// - keychainService: where tokens are kept (tests pass their own so they never touch the app's).
    init(session: URLSession = .shared, keychainService: String = "com.robb.CloudTune.dropbox") {
        self.session = session
        self.keychainService = keychainService
        if let data = Keychain.data(service: keychainService, account: Self.keychainAccount) {
            tokens = try? JSONDecoder().decode(DropboxTokens.self, from: data)
        }
    }

    var isConnected: Bool { tokens != nil }

    // MARK: Sign in / out

    static func authorizeURL(pkce: PKCE) -> URL {
        var c = URLComponents(string: "https://www.dropbox.com/oauth2/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: DropboxConfig.appKey),
            .init(name: "response_type", value: "code"),
            .init(name: "code_challenge", value: pkce.challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "token_access_type", value: "offline"),
            .init(name: "redirect_uri", value: DropboxConfig.redirectURI),
        ]
        return c.url!
    }

    /// Completes sign-in with the URL Dropbox redirected back to.
    func finishSignIn(callbackURL: URL, pkce: PKCE) async throws {
        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw DropboxError.signInFailed(items.first { $0.name == "error_description" }?.value ?? error)
        }
        guard let code = items.first(where: { $0.name == "code" })?.value else {
            throw DropboxError.signInFailed("no authorization code")
        }
        let response = try await tokenRequest([
            "code": code,
            "grant_type": "authorization_code",
            "client_id": DropboxConfig.appKey,
            "code_verifier": pkce.verifier,
            "redirect_uri": DropboxConfig.redirectURI,
        ])
        guard let refresh = response.refreshToken else { throw DropboxError.signInFailed("no refresh token") }
        save(DropboxTokens(accessToken: response.accessToken, refreshToken: refresh,
                           expiresAt: Date().addingTimeInterval(response.expiresIn), accountID: response.accountID))
    }

    /// Signs out: revokes the token at Dropbox (best effort) and forgets it.
    func disconnect() async {
        if let token = tokens?.accessToken {
            var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/auth/token/revoke")!)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try? await session.data(for: req)
        }
        tokens = nil
        Keychain.set(nil, service: keychainService, account: Self.keychainAccount)
    }

    // MARK: Access token

    /// A valid access token, refreshed first if it expires within a minute.
    /// - minimumLifetime: refresh first if the token expires sooner than this (seconds).
    /// Refreshes the token now if it runs out within 15 minutes, so playing a song never has to
    /// wait for that. Called when the app starts or comes back to the foreground.
    func warmUp() async {
        guard tokens != nil else { return }
        _ = try? await accessToken(minimumLifetime: 15 * 60)
    }

    func accessToken(minimumLifetime: TimeInterval = 60) async throws -> String {
        guard let current = tokens else { throw DropboxError.notConnected }
        if current.expiresAt.timeIntervalSinceNow > minimumLifetime { return current.accessToken }
        if let refreshing { return try await refreshing.value.accessToken }

        let task = Task { () throws -> DropboxTokens in
            let response = try await tokenRequest([
                "grant_type": "refresh_token",
                "refresh_token": current.refreshToken,
                "client_id": DropboxConfig.appKey,
            ])
            var updated = current
            updated.accessToken = response.accessToken
            updated.expiresAt = Date().addingTimeInterval(response.expiresIn)
            return updated
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            let updated = try await task.value
            save(updated)
            return updated.accessToken
        } catch DropboxError.http(400, _), DropboxError.http(401, _) {
            // Refresh token revoked (e.g. app removed in Dropbox settings): treat as signed out.
            tokens = nil
            Keychain.set(nil, service: keychainService, account: Self.keychainAccount)
            throw DropboxError.notConnected
        }
    }

    // MARK: Helpers

    private struct TokenResponse: Decodable {
        let accessToken: String
        let expiresIn: TimeInterval
        let refreshToken: String?
        let accountID: String?
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", expiresIn = "expires_in"
            case refreshToken = "refresh_token", accountID = "account_id"
        }
    }

    private func tokenRequest(_ form: [String: String]) async throws -> TokenResponse {
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/oauth2/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/:")
        req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DropboxError.http(status, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func save(_ new: DropboxTokens) {
        tokens = new
        if let data = try? JSONEncoder().encode(new) {
            Keychain.set(data, service: keychainService, account: Self.keychainAccount)
        }
    }

    #if DEBUG
    /// Tests only.
    func setTokensForTesting(_ new: DropboxTokens?) { tokens = new }
    /// Tests only: forget the tokens and their Keychain item, without calling Dropbox.
    func disconnectLocallyForTesting() {
        tokens = nil
        Keychain.set(nil, service: keychainService, account: Self.keychainAccount)
    }
    #endif
}
