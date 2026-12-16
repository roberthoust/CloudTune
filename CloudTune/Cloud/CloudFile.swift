//
//  CloudFile.swift
//  CloudTune
//
//  Where a cloud song lives, and where its downloaded copy is kept on the device.
//

import Foundation

/// A song stored in a cloud service (Dropbox today).
struct CloudFile: Codable, Equatable, Hashable {
    var provider: String        // "dropbox"
    var fileID: String          // the provider's stable file id ("id:…")
    var path: String            // display path in the cloud ("/Music/Album/01 Song.mp3")
    var folderKey: String       // the library folder it was added with ("dropbox:/music/album")

    /// The downloaded copy, in the app's own storage (Application Support/Cloud/<provider>/).
    /// Kept out of iCloud/iTunes backups, since it can always be downloaded again.
    var localURL: URL { Self.localURL(provider: provider, fileID: fileID, path: path) }

    static func localURL(provider: String, fileID: String, path: String) -> URL {
        let ext = (path as NSString).pathExtension.lowercased()
        let safeID = fileID.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
        return cacheDirectory(provider: provider).appendingPathComponent(ext.isEmpty ? safeID : "\(safeID).\(ext)")
    }

    var isDownloaded: Bool { FileManager.default.fileExists(atPath: localURL.path) }

    static func cacheDirectory(provider: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        var dir = base.appendingPathComponent("Cloud", isDirectory: true)
            .appendingPathComponent(provider, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    /// Library folder key for a Dropbox folder path.
    static func dropboxFolderKey(path: String) -> String { "dropbox:" + path.lowercased() }
}

/// A cloud folder added to the library.
struct CloudFolder: Equatable, Hashable, Identifiable {
    let key: String        // library folder key ("dropbox:/music/album")
    let name: String       // shown in the app
    let provider: String   // "dropbox"
    let path: String       // display path in the cloud ("/Music/Album")
    var id: String { key }
}
