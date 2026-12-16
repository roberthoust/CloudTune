//
//  FolderImport.swift
//  CloudTune
//
//  The folder picker plus import, shared by Library, Settings and the welcome screen.
//

import SwiftUI

private struct FolderImportModifier: ViewModifier {
    @Binding var isPresented: Bool

    @EnvironmentObject private var libraryVM: LibraryViewModel
    @EnvironmentObject private var importState: ImportState
    /// Set when a picked folder had no songs directly inside it.
    @State private var emptyFolderName: String?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                FolderPicker { folderURL in
                    isPresented = false
                    Task {
                        importState.isImporting = true
                        let added = await libraryVM.importAndEnrich(folderURL)
                        importState.isImporting = false
                        if added == 0 { emptyFolderName = folderURL.lastPathComponent }
                    }
                }
                .interactiveDismissDisabled(importState.isImporting)
            }
            .alert("No songs found", isPresented: Binding(get: { emptyFolderName != nil },
                                                          set: { if !$0 { emptyFolderName = nil } })) {
                Button("OK") {}
            } message: {
                Text("“\(emptyFolderName ?? "")” has no MP3, FLAC, M4A, WAV or AIFF files directly inside it. Songs in subfolders aren't included yet, so pick the folder that holds the songs (for example, one album folder).")
            }
    }
}

extension View {
    /// Shows the folder picker while `isPresented` is true and imports the folder that's picked.
    func folderImporter(isPresented: Binding<Bool>) -> some View {
        modifier(FolderImportModifier(isPresented: isPresented))
    }
}

// MARK: - Importing single songs

private struct SongImportModifier: ViewModifier {
    @Binding var isPresented: Bool

    @EnvironmentObject private var libraryVM: LibraryViewModel
    @EnvironmentObject private var importState: ImportState

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented,
                          allowedContentTypes: [.audio],   // MP3, FLAC, M4A, WAV, AIFF, …
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    // Only the picked songs, played from where they are (nothing is copied).
                    Task {
                        importState.isImporting = true
                        await libraryVM.importFiles(urls)
                        importState.isImporting = false
                    }
                case .failure(let error):
                    print("❌ Failed to import song: \(error)")
                }
            }
    }
}

extension View {
    /// Shows the file picker for songs while `isPresented` is true and imports the songs that are picked.
    func songImporter(isPresented: Binding<Bool>) -> some View {
        modifier(SongImportModifier(isPresented: isPresented))
    }
}
