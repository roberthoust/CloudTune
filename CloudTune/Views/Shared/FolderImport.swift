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
