import SwiftUI

@main
struct CloudTuneApp: App {
    @StateObject private var libraryVM = LibraryViewModel()
    @StateObject private var playbackVM = PlaybackViewModel()
    @StateObject private var playlistVM = PlaylistViewModel()
    @StateObject private var importState = ImportState()
    @StateObject private var pro = ProStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(libraryVM)
                .environmentObject(playbackVM)
                .environmentObject(playlistVM)
                .environmentObject(importState)
                .environmentObject(pro)
                .tint(Color.appAccent)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // Dropbox: refresh sign-in if it's about to run out and set up the streaming
            // player, so the first Dropbox song plays without waiting for either.
            Task {
                await DropboxTokenStore.shared.warmUp()
                if await DropboxTokenStore.shared.isConnected { AudioEngine.shared.prepareStreaming() }
            }
        }
    }
}
