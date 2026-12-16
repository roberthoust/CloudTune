import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var libraryVM: LibraryViewModel
    @EnvironmentObject var importState: ImportState
    @EnvironmentObject var playbackVM: PlaybackViewModel
    @EnvironmentObject var pro: ProStore
    @State private var showDropbox = false
    @State private var paywallReason: PaywallReason?

    @State private var showFolderPicker = false
    @State private var showFolderManager = false
    @State private var showSongPicker = false
    @State private var showSources = false

    /// First run (or everything removed): show how to get started instead of empty tiles.
    private var showWelcome: Bool {
        libraryVM.hasLoadedLibrary && libraryVM.songs.isEmpty && !importState.isImporting
    }

    var body: some View {
        ZStack {
            NavigationStack {
                Group {
                    if showWelcome {
                        WelcomeView(onAddFolder: { showFolderPicker = true },
                                    onTrySample: DemoSong.song.map { demo in
                                        {
                                            playbackVM.play(song: demo, in: [demo], contextName: "Sample Song")
                                            playbackVM.showPlayer = true
                                        }
                                    })
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 24) {

                                // MARK: - Header
                                Text("Your Library")
                                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                                    .padding(.horizontal)
                                if !libraryVM.songs.isEmpty {
                                    Group {
                                        Text("\(libraryVM.songs.count) songs • \(libraryVM.albums.count) albums")
                                            .font(.footnote)
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal)
                                    }
                                }

                                // MARK: - Navigation Tiles (Vertical List)
                                VStack(spacing: 16) {
                                    LibraryNavTile(title: "Songs", icon: "music.note", destination: SongsView())
                                    LibraryNavTile(title: "Albums", icon: "rectangle.stack", destination: AlbumsView())
                                    LibraryNavTile(title: "Folders", icon: "rectangle.stack", destination: FoldersView())
                                    LibraryNavTile(title: "Playlists", icon: "text.badge.plus", destination: PlaylistScreen())
                                }
                                .padding(.horizontal)

                            }
                            .padding(.top)
                        }
                    }
                }
                .safeAreaInset(edge: .top) {
                    if !libraryVM.unreachableSources.isEmpty {
                        UnreachableSourcesBanner(keys: libraryVM.unreachableSources,
                                                 onAddAgain: { showFolderPicker = true },
                                                 onRemove: { libraryVM.forgetUnreachableSources() })
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button("Import Album/Folder", systemImage: "folder.badge.plus") {
                                showFolderPicker = true
                            }
                            Button("Import Songs", systemImage: "music.note") {
                                showSongPicker = true
                            }
                            Button("Add from Dropbox", systemImage: "icloud.and.arrow.down") {
                                if pro.isPro { showDropbox = true } else { paywallReason = .cloud }
                            }
                            Divider()
                            Button("Manage Sources", systemImage: "folder.badge.gearshape") {
                                showSources = true
                            }
                        } label: {
                            Label("Add", systemImage: "plus")
                                .labelStyle(IconOnlyLabelStyle())
                                .padding(10)
                                .background(Color.appAccent.opacity(0.1))
                                .clipShape(Circle())
                        }
                    }
                }
                .folderImporter(isPresented: $showFolderPicker)
                .songImporter(isPresented: $showSongPicker)
                .navigationDestination(isPresented: $showSources) { SourcesView() }
                .sheet(isPresented: $showDropbox) { DropboxSheet() }
                .sheet(item: $paywallReason) { PaywallView(reason: $0) }
            }
            if importState.isImporting {
                ZStack {
                    Color.black.opacity(0.3).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(1.5)
                        Text("Importing…")
                            .foregroundColor(.white)
                            .font(.headline)
                        Text("Please wait while we process your files.")
                            .foregroundColor(.white)
                            .font(.footnote)
                    }
                    .padding()
                    .background(Color.black.opacity(0.7))
                    .cornerRadius(12)
                }
            }
        }
        .disabled(importState.isImporting)
        .allowsHitTesting(!importState.isImporting)
    }
}

// MARK: - Modern/Futuristic Nav Tile
struct LibraryNavTile<Destination: View>: View {
    let title: String
    let icon: String
    let destination: Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.appAccent.opacity(0.2))
                        .frame(width: 60, height: 60)
                        .shadow(color: Color.appAccent.opacity(0.3), radius: 6, x: 0, y: 2)

                    Image(systemName: icon)
                        .font(.title2)
                        .foregroundColor(Color.appAccent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("Browse \(title.lowercased())")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .foregroundColor(.gray)
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .cornerRadius(16)
            .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: 2)
        }
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

/// Shown when folders or songs CloudTune had access to can't be opened any more.
private struct UnreachableSourcesBanner: View {
    let keys: [String]
    let onAddAgain: () -> Void
    let onRemove: () -> Void

    private var message: String {
        let names = keys.map { URL(fileURLWithPath: $0).lastPathComponent }
        let list = names.count <= 2 ? names.map { "“\($0)”" }.joined(separator: " and ")
                                    : "\(names.count) folders"
        return "Can't open \(list). It may have been moved, renamed or deleted. Add it again to keep playing its songs."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .symbolRenderingMode(.multicolor)
            HStack {
                Button("Add Again", action: onAddAgain)
                    .buttonStyle(.borderedProminent)
                Button("Remove", role: .destructive, action: onRemove)
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 6)
    }
}
