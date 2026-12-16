//
//  SourcesView.swift
//  CloudTune
//
//  Everything the library is made of, in one place: imported folders, songs imported on
//  their own, Dropbox folders, hidden songs and Dropbox downloads. Add or remove any of them.
//  Opened from the Library "+" menu and from Settings.
//

import SwiftUI

struct SourcesView: View {
    @EnvironmentObject private var libraryVM: LibraryViewModel
    @EnvironmentObject private var pro: ProStore
    @ObservedObject private var downloads = CloudDownloads.shared

    @State private var showFolderPicker = false
    @State private var showSongPicker = false
    @State private var showDropbox = false
    @State private var paywallReason: PaywallReason?
    @State private var pendingRemoval: Removal?
    @State private var storageUsed: Int64 = 0

    /// Something waiting for "Remove?" to be confirmed.
    private enum Removal: Identifiable {
        case folder(URL)
        case dropboxFolder(CloudFolder)
        case allDownloads

        var id: String {
            switch self {
            case .folder(let url): return "folder:" + url.path
            case .dropboxFolder(let folder): return folder.key
            case .allDownloads: return "downloads"
            }
        }
    }

    var body: some View {
        List {
            addSection
            foldersSection
            dropboxSection
            singleSongsSection
            hiddenSection
            downloadsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sources")
        .tint(Color.appAccent)
        .folderImporter(isPresented: $showFolderPicker)
        .songImporter(isPresented: $showSongPicker)
        .sheet(isPresented: $showDropbox) { DropboxSheet() }
        .sheet(item: $paywallReason) { PaywallView(reason: $0) }
        .confirmationDialog(removalTitle, isPresented: Binding(get: { pendingRemoval != nil },
                                                               set: { if !$0 { pendingRemoval = nil } }),
                            titleVisibility: .visible, presenting: pendingRemoval) { removal in
            Button(removal.id == "downloads" ? "Remove Downloads" : "Remove", role: .destructive) { perform(removal) }
        } message: { removal in
            Text(removalMessage(removal))
        }
        .task(id: downloads.revision) {
            storageUsed = await Task.detached { CloudDownloads.storageUsed() }.value
        }
    }

    // MARK: - Sections

    private var addSection: some View {
        Section {
            Button { showFolderPicker = true } label: {
                Label("Add a Folder", systemImage: "folder.badge.plus")
            }
            Button { showSongPicker = true } label: {
                Label("Add Songs", systemImage: "music.note")
            }
            Button {
                if pro.isPro { showDropbox = true } else { paywallReason = .cloud }
            } label: {
                Label("Add from Dropbox", systemImage: pro.isPro ? "icloud.and.arrow.down" : "lock.fill")
            }
        }
    }

    @ViewBuilder
    private var foldersSection: some View {
        if !libraryVM.savedFolders.isEmpty {
            Section {
                ForEach(libraryVM.savedFolders, id: \.self) { folder in
                    SourceRow(icon: "folder", title: folder.lastPathComponent,
                              subtitle: songCountText(libraryVM.songs(in: folder).count)) {
                        RemoveButton { pendingRemoval = .folder(folder) }
                    }
                }
            } header: {
                Text("Folders")
            } footer: {
                Text("Removing a folder only removes it from CloudTune. Its files stay on your iPhone.")
            }
        }
    }

    @ViewBuilder
    private var dropboxSection: some View {
        if !libraryVM.cloudFolders.isEmpty {
            Section {
                ForEach(libraryVM.cloudFolders) { folder in
                    let songs = libraryVM.songs(inCloudFolder: folder)
                    let onPhone = downloads.revision >= 0 ? songs.filter { $0.cloud?.isDownloaded ?? false }.count : 0
                    SourceRow(icon: "icloud", title: folder.name,
                              subtitle: songCountText(songs.count) + (onPhone > 0 ? " · \(onPhone) on iPhone" : "")) {
                        Menu {
                            SongGroupMenuItems(songs: songs) { pendingRemoval = .dropboxFolder(folder) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .imageScale(.large)
                                .accessibilityLabel("Options for \(folder.name)")
                        }
                        RemoveButton { pendingRemoval = .dropboxFolder(folder) }
                    }
                }
            } header: {
                Text("Dropbox Folders")
            } footer: {
                Text("Removing a folder removes its songs and their downloads from CloudTune. Nothing in Dropbox changes.")
            }
        }
    }

    @ViewBuilder
    private var singleSongsSection: some View {
        let singles = libraryVM.songs.filter(libraryVM.isImportedOnItsOwn)
        if !singles.isEmpty {
            Section {
                ForEach(singles) { song in
                    SourceRow(icon: "music.note", title: song.title,
                              subtitle: song.artist.isEmpty ? "Unknown Artist" : song.artist) {
                        RemoveButton { libraryVM.removeImportedFile(song.url) }
                    }
                }
            } header: {
                Text("Songs")
            } footer: {
                Text("Songs you added one by one. Removing one leaves the file where it is.")
            }
        }
    }

    @ViewBuilder
    private var hiddenSection: some View {
        if !libraryVM.hiddenSongs.isEmpty {
            Section {
                ForEach(libraryVM.hiddenSongs) { hidden in
                    SourceRow(icon: hidden.song.cloud != nil ? "icloud" : "music.note",
                              title: hidden.song.title,
                              subtitle: hidden.song.artist.isEmpty ? hidden.song.album : hidden.song.artist) {
                        Button("Restore") { libraryVM.restore([hidden]) }
                            .buttonStyle(.borderless)
                            .font(.subheadline.weight(.semibold))
                    }
                }
                if libraryVM.hiddenSongs.count > 1 {
                    Button("Restore All") { libraryVM.restore(libraryVM.hiddenSongs) }
                }
            } header: {
                Text("Hidden Songs")
            } footer: {
                Text("Songs you removed from a folder you kept. They stay out of your library until you restore them.")
            }
        }
    }

    @ViewBuilder
    private var downloadsSection: some View {
        if !libraryVM.cloudFolders.isEmpty || storageUsed > 0 {
            Section {
                LabeledContent("Dropbox songs on iPhone", value: storageUsed.formattedFileSize)
                if storageUsed > 0 {
                    Button("Remove All Downloads", role: .destructive) { pendingRemoval = .allDownloads }
                }
            } header: {
                Text("Downloads")
            } footer: {
                Text("Dropbox songs download when you play them, or when you choose Download from a long-press menu. Removed downloads download again when played.")
            }
        }
    }

    // MARK: - Removing

    private var removalTitle: String {
        switch pendingRemoval {
        case .folder(let url): return "Remove “\(url.lastPathComponent)”?"
        case .dropboxFolder(let folder): return "Remove “\(folder.name)”?"
        case .allDownloads: return "Remove all downloads?"
        case nil: return ""
        }
    }

    private func removalMessage(_ removal: Removal) -> String {
        switch removal {
        case .folder: return "Its songs are removed from CloudTune. The files stay on your iPhone."
        case .dropboxFolder: return "Its songs and their downloads are removed from CloudTune. Nothing in Dropbox changes."
        case .allDownloads: return "This frees \(storageUsed.formattedFileSize). Songs stay in your library and download again when played."
        }
    }

    private func perform(_ removal: Removal) {
        switch removal {
        case .folder(let url): libraryVM.removeFolder(url)
        case .dropboxFolder(let folder): libraryVM.removeCloudFolder(folder)
        case .allDownloads: downloads.removeAllDownloads()
        }
        pendingRemoval = nil
    }

    private func songCountText(_ n: Int) -> String { "\(n) song\(n == 1 ? "" : "s")" }
}

// MARK: - Rows

private struct SourceRow<Actions: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Color.appAccent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            HStack(spacing: 14) { actions() }
        }
        .padding(.vertical, 2)
    }
}

private struct RemoveButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .imageScale(.large)
                .foregroundStyle(.red)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove")
    }
}
