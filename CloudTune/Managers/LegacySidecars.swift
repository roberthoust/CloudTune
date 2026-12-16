//
//  LegacySidecars.swift
//  CloudTune
//
//  Older versions wrote `.metadata/<song>.json` next to people's audio files. CloudTune no longer
//  writes anything into users' folders; this removes those old files. Only files CloudTune wrote
//  are touched (recognized by their exact keys), and a `.metadata` folder is removed only once empty.
//

import Foundation

enum LegacySidecars {
    static let folderName = ".metadata"
    /// Keys every sidecar CloudTune wrote has; other apps' JSON is left alone.
    private static let signature: Set<String> = ["source", "confidence", "title", "artist", "album", "musicBrainzReleaseID"]

    /// True when `file` is a sidecar CloudTune wrote.
    static func isOurs(_ file: URL) -> Bool {
        guard file.pathExtension == "json",
              file.deletingLastPathComponent().lastPathComponent == folderName,
              let data = try? Data(contentsOf: file),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return signature.isSubset(of: Set(dict.keys))
    }

    /// Removes the sidecar for one audio file, if CloudTune wrote it.
    static func remove(for audioURL: URL, fileManager fm: FileManager = .default) {
        let folder = audioURL.deletingLastPathComponent().appendingPathComponent(folderName)
        let file = folder.appendingPathComponent(audioURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("json")
        if isOurs(file) { try? fm.removeItem(at: file) }
        removeIfEmpty(folder, fileManager: fm)
    }

    /// Removes every CloudTune sidecar under `root` (any depth). Returns how many files were removed.
    @discardableResult
    static func cleanUp(in root: URL, fileManager fm: FileManager = .default) -> Int {
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsPackageDescendants]) else { return 0 }
        var folders: [URL] = []
        for case let url as URL in walker where url.lastPathComponent == folderName {
            folders.append(url)
            walker.skipDescendants()
        }
        var removed = 0
        for folder in folders {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where isOurs(file) {
                if (try? fm.removeItem(at: file)) != nil { removed += 1 }
            }
            removeIfEmpty(folder, fileManager: fm)
        }
        return removed
    }

    private static func removeIfEmpty(_ folder: URL, fileManager fm: FileManager) {
        guard let rest = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        // ".DS_Store" alone still counts as empty.
        if rest.allSatisfy({ $0 == ".DS_Store" }) { try? fm.removeItem(at: folder) }
    }
}
