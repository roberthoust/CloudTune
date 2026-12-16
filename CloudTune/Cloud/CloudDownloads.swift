//
//  CloudDownloads.swift
//  CloudTune
//
//  Downloads cloud songs into the app's storage before they play (and the next one ahead of time).
//  One download per song at a time, however many places ask for it.
//

import AVFoundation
import Foundation

@MainActor
final class CloudDownloads: ObservableObject {
    static let shared = CloudDownloads()

    /// Songs being downloaded right now (by song id), for progress indicators.
    @Published private(set) var inFlight: Set<String> = []

    /// Called after a song finishes downloading (the library reads its tags then).
    var onDownloaded: ((Song) async -> Void)?

    private var tasks: [String: Task<Void, Error>] = [:]
    private let client = DropboxClient()

    func isDownloading(_ songID: String) -> Bool { inFlight.contains(songID) }

    /// Makes sure the song's file is on the device. Returns immediately for local or downloaded songs.
    func ensureDownloaded(_ song: Song) async throws {
        guard let cloud = song.cloud, !cloud.isDownloaded else { return }
        if let running = tasks[song.id] { return try await running.value }

        let task = Task { [client] in
            switch cloud.provider {
            case "dropbox": try await client.download(fileID: cloud.fileID, to: cloud.localURL)
            default: throw DropboxError.signInFailed("unknown cloud service \(cloud.provider)")
            }
        }
        tasks[song.id] = task
        inFlight.insert(song.id)
        defer {
            tasks[song.id] = nil
            inFlight.remove(song.id)
        }
        try await task.value
        await onDownloaded?(song)
    }

    /// Deletes downloaded copies (they download again when played). Returns the bytes freed.
    @discardableResult
    func removeDownloads(for songs: [Song]) -> Int64 {
        var freed: Int64 = 0
        for song in songs {
            guard let url = song.cloud?.localURL,
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64 else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        return freed
    }
}

/// Tags read from a downloaded file (nil when the file doesn't have that tag).
struct FileTags: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var duration: Double?
    var artwork: Data?

    static func read(_ url: URL) async -> FileTags {
        let asset = AVURLAsset(url: url)
        var tags = FileTags()
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
            tags.duration = seconds
        }
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first,
                  let value = try? await item.load(.stringValue) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        tags.title = await string(.commonIdentifierTitle)
        tags.artist = await string(.commonIdentifierArtist)
        tags.album = await string(.commonIdentifierAlbumName)
        if let art = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first {
            tags.artwork = try? await art.load(.dataValue)
        }
        return tags
    }
}
