//
//  FoldersView.swift
//  CloudTune
//
//  Created by Robert Houst on 9/1/25.
//

import SwiftUI
import UIKit

// MARK: - Artwork view
private struct FolderArtwork: View {
    let artworkID: String?
    let side: CGFloat

    var body: some View {
        ArtworkThumbView(artworkID: artworkID)
            .frame(width: side, height: side)
            .cornerRadius(side * 0.1)
            .clipped()
    }
}

// MARK: - Folder items (local folders and Dropbox folders)
private struct FolderItem: Identifiable {
    enum Source { case local(URL), dropbox(CloudFolder) }
    let source: Source
    let songs: [Song]

    var id: String {
        switch source {
        case .local(let url): return url.standardizedFileURL.path
        case .dropbox(let folder): return folder.key
        }
    }
    var title: String {
        switch source {
        case .local(let url): return url.lastPathComponent
        case .dropbox(let folder): return folder.name
        }
    }
    var isDropbox: Bool { if case .dropbox = source { return true } else { return false } }
}

// MARK: - FoldersView
struct FoldersView: View {
    @EnvironmentObject var libraryVM: LibraryViewModel

    @State private var isGridView = true
    @State private var items: [FolderItem] = []
    @State private var folderToRemove: FolderItem?

    private let grid = [
        GridItem(.flexible(), spacing: 20),
        GridItem(.flexible(), spacing: 20)
    ]

    var body: some View {
        VStack {
            // Top-right toggle button (same behavior/feel as Albums)
            HStack {
                Spacer()
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        isGridView.toggle()
                    }
                }) {
                    Image(systemName: isGridView ? "list.bullet" : "square.grid.2x2")
                        .imageScale(.large)
                        .foregroundColor(Color("appAccent"))
                }
                .accessibilityLabel(isGridView ? "Show as list" : "Show as grid")
                .padding(.trailing, 20)
            }

            ScrollView {
                if isGridView {
                    LazyVGrid(columns: grid, spacing: 24) {
                        folderItems
                    }
                    .transition(.opacity.combined(with: .scale))
                    .animation(.easeInOut(duration: 0.3), value: isGridView)
                } else {
                    LazyVStack(spacing: 16) {
                        folderItems
                    }
                    .padding(.horizontal, 12)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: isGridView)
                }
                Spacer(minLength: 100) // extra scroll space so MiniPlayer doesn't overlap folder names
            }
            .overlay {
                if libraryVM.savedFolders.isEmpty && libraryVM.cloudFolders.isEmpty {
                    ContentUnavailableView("No Folders", systemImage: "folder",
                                           description: Text("Songs you imported one by one are under Songs. Add a folder with + in the Library tab."))
                }
            }
            .padding(.top, 6)
            .onAppear { rebuildItems() }
            .onChange(of: libraryVM.savedFolders) { _, _ in rebuildItems() }
            .onChange(of: libraryVM.cloudFolders) { _, _ in rebuildItems() }
            .onChange(of: libraryVM.songs) { _, _ in rebuildItems() }
        }
        .navigationTitle("Folders")
        .tint(Color("appAccent"))
        .confirmationDialog(removeTitle, isPresented: Binding(get: { folderToRemove != nil },
                                                              set: { if !$0 { folderToRemove = nil } }),
                            titleVisibility: .visible, presenting: folderToRemove) { item in
            Button("Remove Folder", role: .destructive) { remove(item) }
        } message: { item in
            Text(item.isDropbox
                 ? "Its songs and their downloads are removed from CloudTune. Nothing in Dropbox changes."
                 : "Its songs are removed from CloudTune. The files stay on your iPhone.")
        }
    }

    private var removeTitle: String { "Remove “\(folderToRemove?.title ?? "")”?" }

    private func remove(_ item: FolderItem) {
        switch item.source {
        case .local(let url): libraryVM.removeFolder(url)
        case .dropbox(let folder): libraryVM.removeCloudFolder(folder)
        }
        folderToRemove = nil
    }

    @ViewBuilder
    private var folderItems: some View {
        ForEach(items) { item in
            let firstArtwork = item.songs.first?.artworkID

            NavigationLink(destination: FolderDetailView(title: item.title, songs: item.songs)) {
                if isGridView {
                    VStack(spacing: 10) {
                        FolderArtwork(artworkID: firstArtwork, side: 140)
                            .overlay(alignment: .bottomTrailing) {
                                if item.isDropbox { DropboxFolderBadge().padding(6) }
                            }

                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(width: 140)
                    }
                    .padding(.vertical, 6)
                    .frame(width: 160)
                    .contentShape(Rectangle())
                } else {
                    HStack {
                        FolderArtwork(artworkID: firstArtwork, side: 70)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.system(size: 16, weight: .semibold, design: .rounded))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .shadow(color: Color.primary.opacity(0.06), radius: 1, x: 0, y: 1)

                            HStack(spacing: 4) {
                                if item.isDropbox {
                                    Image(systemName: "icloud").accessibilityLabel("Dropbox")
                                }
                                Text("\(item.songs.count) item\(item.songs.count == 1 ? "" : "s")")
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }

                        Spacer()
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color(.systemBackground).opacity(0.7))
                            .shadow(color: Color("appAccent").opacity(0.08), radius: 4, x: 0, y: 2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color("appAccent").opacity(0.11), lineWidth: 0.7)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
            }
            .tint(Color("appAccent"))
            .contextMenu {
                SongGroupMenuItems(songs: item.songs) { folderToRemove = item }
            }
        }
    }

    private func rebuildItems() {
        // Snapshot to avoid repeatedly touching @Published on a background thread.
        let folders = libraryVM.savedFolders
        let cloudFolders = libraryVM.cloudFolders
        let allSongs = libraryVM.songs

        Task.detached(priority: .utility) {
            var result: [FolderItem] = []
            result.reserveCapacity(folders.count + cloudFolders.count)

            // Each song belongs to its closest imported folder.
            let paths = folders.map { $0.standardizedFileURL.path }
            let byOwner = Dictionary(grouping: allSongs.filter { $0.cloud == nil }) {
                LibraryViewModel.owningFolder(ofPath: $0.url.standardizedFileURL.path, among: paths) ?? ""
            }
            for folder in folders {
                let items = byOwner[folder.standardizedFileURL.path] ?? []
                result.append(FolderItem(source: .local(folder), songs: items))   // empty ones too
            }
            let byFolder = Dictionary(grouping: allSongs.filter { $0.cloud != nil }) { $0.cloud!.folderKey }
            for folder in cloudFolders {
                result.append(FolderItem(source: .dropbox(folder), songs: byFolder[folder.key] ?? []))
            }

            // Stable sort by folder name
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

            let items = result   // hand a finished copy to the main actor
            await MainActor.run {
                self.items = items
            }
        }
    }
}

/// Small cloud mark on a Dropbox folder's cover.
private struct DropboxFolderBadge: View {
    var body: some View {
        Image(systemName: "icloud.fill")
            .font(.caption)
            .foregroundStyle(.white)
            .padding(5)
            .background(Circle().fill(Color.appAccent))
            .accessibilityLabel("Dropbox folder")
    }
}
