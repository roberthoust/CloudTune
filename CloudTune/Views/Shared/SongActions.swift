//
//  SongActions.swift
//  CloudTune
//
//  What every song row shares: the Dropbox badge and the long-press menu
//  (Add to Playlist, Download / Remove Download, Remove from Library).
//

import SwiftUI

/// Shows where a Dropbox song is: a cloud outline means it's in Dropbox and downloads when
/// played, and a cloud with a checkmark means it's on the phone and plays right away.
/// Local songs show nothing.
struct CloudBadge: View {
    let song: Song
    @ObservedObject private var downloads = CloudDownloads.shared

    var body: some View {
        if let cloud = song.cloud {
            Group {
                if downloads.isDownloading(song.id) {
                    ProgressView()
                        .accessibilityLabel("Downloading")
                } else if downloads.revision >= 0, cloud.isDownloaded {   // revision: redraw on change
                    Image(systemName: "checkmark.icloud")
                        .foregroundStyle(Color.appAccent)
                        .accessibilityLabel("Downloaded from Dropbox")
                } else {
                    Image(systemName: downloads.queued.contains(song.id) ? "icloud.and.arrow.down" : "icloud")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("In Dropbox, downloads when played")
                }
            }
            .imageScale(.medium)
        }
    }
}

/// Long-press menu items for one song.
struct SongMenuItems: View {
    let song: Song
    @EnvironmentObject private var libraryVM: LibraryViewModel
    @EnvironmentObject private var playbackVM: PlaybackViewModel
    @ObservedObject private var downloads = CloudDownloads.shared

    var body: some View {
        Button {
            playbackVM.songToAddToPlaylist = song
            playbackVM.showAddToPlaylistSheet = true
        } label: {
            Label("Add to Playlist", systemImage: "text.badge.plus")
        }

        if let cloud = song.cloud {
            if downloads.revision >= 0, cloud.isDownloaded {
                Button {
                    downloads.removeDownloads(for: [song])
                } label: {
                    Label("Remove Download", systemImage: "icloud.slash")
                }
            } else if !downloads.isDownloading(song.id) {
                Button {
                    downloads.download([song])
                } label: {
                    Label("Download", systemImage: "icloud.and.arrow.down")
                }
            }
        }

        Divider()

        Button(role: .destructive) {
            libraryVM.removeFromLibrary([song])
        } label: {
            Label("Remove from Library", systemImage: "minus.circle")
        }
    }
}

/// Long-press menu items for a group of songs (an album or a folder's songs).
/// `onRemove` asks for confirmation before removing, since it's more than one song.
struct SongGroupMenuItems: View {
    let songs: [Song]
    let onRemove: () -> Void
    @ObservedObject private var downloads = CloudDownloads.shared

    private var cloudSongs: [Song] { songs.filter { $0.cloud != nil } }

    var body: some View {
        let cloud = cloudSongs
        if !cloud.isEmpty, downloads.revision >= 0 {
            if cloud.contains(where: { !($0.cloud?.isDownloaded ?? true) }) {
                Button {
                    downloads.download(cloud)
                } label: {
                    Label("Download", systemImage: "icloud.and.arrow.down")
                }
            }
            if cloud.contains(where: { $0.cloud?.isDownloaded ?? false }) {
                Button {
                    downloads.removeDownloads(for: cloud)
                } label: {
                    Label("Remove Downloads", systemImage: "icloud.slash")
                }
            }
            Divider()
        }
        Button(role: .destructive, action: onRemove) {
            Label("Remove from Library", systemImage: "minus.circle")
        }
    }
}

extension Int64 {
    /// "12.3 MB"
    var formattedFileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
