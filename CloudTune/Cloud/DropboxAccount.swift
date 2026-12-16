//
//  DropboxAccount.swift
//  CloudTune
//
//  Dropbox connection state for the UI, and the connect / disconnect actions.
//

import AuthenticationServices
import SwiftUI

@MainActor
final class DropboxAccount: ObservableObject {
    static let shared = DropboxAccount()

    @Published private(set) var isConnected = false

    private init() {
        Task { isConnected = await DropboxTokenStore.shared.isConnected }
    }

    /// Opens Dropbox's sign-in page in the system's secure browser sheet and finishes sign-in.
    /// CloudTune never sees the password. Throws if the user cancels or Dropbox refuses.
    func connect(using webAuth: WebAuthenticationSession) async throws {
        let pkce = PKCE.make()
        let callback = try await webAuth.authenticate(
            using: DropboxTokenStore.authorizeURL(pkce: pkce),
            callbackURLScheme: DropboxConfig.callbackScheme,
            preferredBrowserSession: .shared
        )
        try await DropboxTokenStore.shared.finishSignIn(callbackURL: callback, pkce: pkce)
        isConnected = true
    }

    /// Signs out of Dropbox. Dropbox songs stay in the library; downloaded ones keep playing.
    func disconnect() async {
        await DropboxTokenStore.shared.disconnect()
        isConnected = false
    }

    /// Re-checks after an API call fails with "not connected" (e.g. access revoked in Dropbox).
    func refresh() async {
        isConnected = await DropboxTokenStore.shared.isConnected
    }
}
