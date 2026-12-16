//
//  DropboxSheet.swift
//  CloudTune
//
//  "Add from Dropbox": connect if needed, browse folders, add one to the library.
//

import AuthenticationServices
import SwiftUI

struct DropboxSheet: View {
    @ObservedObject private var account = DropboxAccount.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth

    @State private var connecting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if account.isConnected {
                    DropboxFolderView(entry: .root, onAdded: { dismiss() })
                } else {
                    connectView
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Dropbox", isPresented: Binding(get: { errorMessage != nil },
                                                   set: { if !$0 { errorMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .tint(Color("appAccent"))
    }

    private var connectView: some View {
        VStack(spacing: 20) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(Color("appAccent"))
            Text("Play music from Dropbox")
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text("Sign in on Dropbox's own page. CloudTune gets read-only access: it can list your folders and download the songs you play, and can't change or delete anything.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task {
                    connecting = true
                    defer { connecting = false }
                    do {
                        try await account.connect(using: webAuth)
                    } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                        // User closed the sign-in sheet.
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } label: {
                ZStack {
                    Text("Connect Dropbox").font(.headline).opacity(connecting ? 0 : 1)
                    if connecting { ProgressView().tint(.white) }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .disabled(connecting)
        }
        .padding(24)
        .frame(maxWidth: 520)
        .navigationTitle("Dropbox")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One Dropbox folder: its subfolders (to open) and songs, with "Add This Folder".
struct DropboxFolderView: View {
    let entry: DropboxEntry
    let onAdded: () -> Void

    @EnvironmentObject private var libraryVM: LibraryViewModel
    @State private var entries: [DropboxEntry] = []
    @State private var loading = true
    @State private var errorMessage: String?

    private var songs: [DropboxEntry] { entries.filter(\.isAudio) }
    private var folders: [DropboxEntry] { entries.filter(\.isFolder) }

    var body: some View {
        List {
            if !folders.isEmpty {
                Section("Folders") {
                    ForEach(folders) { folder in
                        NavigationLink {
                            DropboxFolderView(entry: folder, onAdded: onAdded)
                        } label: {
                            Label(folder.name, systemImage: "folder")
                        }
                    }
                }
            }
            if !songs.isEmpty {
                Section("\(songs.count) song\(songs.count == 1 ? "" : "s")") {
                    ForEach(songs) { song in
                        Label((song.name as NSString).deletingPathExtension, systemImage: "music.note")
                            .lineLimit(1)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if loading {
                ProgressView()
            } else if let errorMessage {
                ContentUnavailableView("Couldn't load this folder", systemImage: "wifi.exclamationmark",
                                       description: Text(errorMessage))
            } else if entries.isEmpty {
                ContentUnavailableView("Empty folder", systemImage: "folder",
                                       description: Text("There's nothing in this folder."))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !songs.isEmpty {
                Button {
                    libraryVM.addDropboxFolder(entry, files: songs)
                    onAdded()
                } label: {
                    Label("Add This Folder (\(songs.count) song\(songs.count == 1 ? "" : "s"))",
                          systemImage: "plus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = entries.isEmpty
        defer { loading = false }
        do {
            entries = try await DropboxClient().listFolder(path: entry.pathLower ?? "")
            errorMessage = nil
        } catch DropboxError.notConnected {
            await DropboxAccount.shared.refresh()   // back to the connect screen
        } catch {
            errorMessage = "Check your internet connection and pull down to try again."
        }
    }
}

extension DropboxEntry {
    /// The top of the user's Dropbox.
    static let root = DropboxEntry(kind: .folder, name: "Dropbox", id: "", pathLower: "", pathDisplay: "")
}
