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
    /// Goes up whenever a download finishes or is removed, so views showing
    /// "downloaded" badges update.
    @Published private(set) var revision = 0
    /// Songs waiting in the "Download" queue (by song id).
    @Published private(set) var queued: Set<String> = []
    private var queue: [Song] = []
    private var queueTask: Task<Void, Never>?

    /// Called after a song finishes downloading (the library reads its tags then).
    var onDownloaded: ((Song) async -> Void)?

    private var tasks: [String: Task<Void, Error>] = [:]
    private let client: DropboxClient

    init(client: DropboxClient = DropboxClient()) { self.client = client }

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
        revision += 1
        await onDownloaded?(song)
    }

    /// Formats that play while they download. M4A isn't streamed: the streaming player
    /// doesn't parse it reliably, so those download first (as before).
    nonisolated static func canStream(_ song: Song) -> Bool {
        guard let cloud = song.cloud else { return false }
        let ext = (cloud.path as NSString).pathExtension.lowercased()
        return ["mp3", "flac", "wav", "aif", "aiff"].contains(ext)
    }

    private var streamLinks: [String: (url: URL, expires: Date)] = [:]

    /// A link the player can stream the song from while it downloads (Dropbox links last 4 hours;
    /// they're reused for 3).
    func streamURL(for song: Song) async throws -> URL {
        guard let cloud = song.cloud, cloud.provider == "dropbox" else { throw DropboxError.notConnected }
        if let cached = streamLinks[cloud.fileID], cached.expires > Date() { return cached.url }
        let url = try await client.temporaryLink(fileID: cloud.fileID)
        streamLinks[cloud.fileID] = (url, Date().addingTimeInterval(3 * 3600))
        return url
    }

    /// Gets streaming links ahead of time for songs likely to be played next (an album or folder
    /// that's open, the rest of the queue), so tapping one starts without asking Dropbox first.
    /// Up to 25 at a time, 4 at once; links already fetched are skipped.
    func prepareStreams(for songs: [Song]) {
        let wanted = songs.filter { song in
            guard Self.canStream(song), let cloud = song.cloud, !cloud.isDownloaded else { return false }
            return (streamLinks[cloud.fileID]?.expires ?? .distantPast) <= Date()
        }.prefix(25)
        guard !wanted.isEmpty else { return }
        Task { [weak self] in
            for batch in Array(wanted).chunked(into: 4) {
                await withTaskGroup(of: Void.self) { group in
                    for song in batch {
                        group.addTask { @MainActor [weak self] in _ = try? await self?.streamURL(for: song) }
                    }
                }
            }
        }
    }

    /// Downloads songs to keep them on the phone (one at a time, in the background).
    func download(_ songs: [Song]) {
        let waiting = Set(queue.map(\.id))
        let new = songs.filter { $0.cloud.map { !$0.isDownloaded } ?? false && !waiting.contains($0.id) }
        queue += new
        queued.formUnion(new.map(\.id))
        guard queueTask == nil, !queue.isEmpty else { return }
        queueTask = Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let song = self.queue.removeFirst()
                do { try await self.ensureDownloaded(song) }
                catch { print("❌ Download failed for \(song.title): \(error)") }
                self.queued.remove(song.id)
            }
            self?.queueTask = nil
        }
    }

    /// Space used by downloaded Dropbox songs, in bytes.
    nonisolated static func storageUsed() -> Int64 {
        let dir = CloudFile.cacheDirectory(provider: "dropbox")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Deletes every downloaded Dropbox song (they download again when played). Returns the bytes freed.
    @discardableResult
    func removeAllDownloads() -> Int64 {
        queue.removeAll()
        queued.removeAll()
        let dir = CloudFile.cacheDirectory(provider: "dropbox")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var freed: Int64 = 0
        for url in files {
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        revision += 1
        return freed
    }

    /// Reads a cloud song's tags without downloading the whole song: just the start of the file,
    /// where MP3, FLAC and most M4A files keep their tags and cover. Empty if they aren't there.
    func readTagsAhead(_ song: Song) async -> FileTags {
        guard let cloud = song.cloud, cloud.provider == "dropbox" else { return FileTags() }
        if cloud.isDownloaded { return await FileTags.read(cloud.localURL) }
        do {
            let ext = cloud.localURL.pathExtension.lowercased()
            var data = try await client.downloadStart(fileID: cloud.fileID, bytes: 256 * 1024)

            if ["m4a", "mp4", "m4b", "alac"].contains(ext) {
                // M4A keeps its tags in a "moov" box, at the start or after the audio at the end.
                let boxes = FileTags.mp4Boxes(data)
                if let moov = boxes.first(where: { $0.type == "moov" }), moov.size > 0 {
                    let end = moov.offset + moov.size
                    if end > data.count, end <= 16 * 1024 * 1024 {
                        data = try await client.downloadStart(fileID: cloud.fileID, bytes: end)
                    }
                } else if let mdat = boxes.first(where: { $0.type == "mdat" }), mdat.size > 0 {
                    // Audio first: skip it and fetch what follows, then join it to the header.
                    let tail = try await client.downloadTail(fileID: cloud.fileID, from: mdat.offset + mdat.size)
                    var joined = Data(data.prefix(mdat.offset))
                    joined.append(tail)
                    data = joined
                }
                // The whole moov box is there, so the length is right too.
                return await FileTags.read(start: data, fileExtension: ext, keepDuration: true)
            }

            // MP3 tags with a big cover can be longer: fetch the whole tag (up to 8 MB).
            if let size = FileTags.id3TagSize(data), size > data.count, size <= 8 * 1024 * 1024 {
                data = try await client.downloadStart(fileID: cloud.fileID, bytes: size + 4096)
            }
            return await FileTags.read(start: data, fileExtension: ext, keepDuration: false)
        } catch {
            print("⚠️ Couldn't read tags for \(song.title): \(error)")
            return FileTags()
        }
    }

    /// Deletes downloaded copies (they download again when played). Returns the bytes freed.
    @discardableResult
    func removeDownloads(for songs: [Song]) -> Int64 {
        let ids = Set(songs.map(\.id))
        queue.removeAll { ids.contains($0.id) }
        queued.subtract(ids)
        defer { revision += 1 }
        var freed: Int64 = 0
        for song in songs where !inFlight.contains(song.id) {
            guard let url = song.cloud?.localURL,
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64 else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        return freed
    }
}

/// Tags read from a song file (nil when the file doesn't have that tag).
struct FileTags: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var trackNumber: Int?
    var duration: Double?
    var artwork: Data?

    var isEmpty: Bool { title == nil && artist == nil && album == nil && trackNumber == nil && artwork == nil }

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

        // Track number isn't a common tag: look in the MP3 (TRCK) and iTunes (trkn) tags.
        let all = (try? await asset.load(.metadata)) ?? []
        for id in [AVMetadataIdentifier.id3MetadataTrackNumber, .iTunesMetadataTrackNumber] {
            for item in AVMetadataItem.metadataItems(from: all, filteredByIdentifier: id) {
                if let n = await trackNumber(from: item) { tags.trackNumber = n; break }
            }
            if tags.trackNumber != nil { break }
        }
        return tags
    }

    /// Reads tags from part of a file. Duration is left out unless `keepDuration` (it usually
    /// can't be known from part of a file).
    static func read(start data: Data, fileExtension ext: String, keepDuration: Bool) async -> FileTags {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tags-\(UUID().uuidString)")
            .appendingPathExtension(ext.isEmpty ? "mp3" : ext)
        guard (try? data.write(to: url)) != nil else { return FileTags() }
        defer { try? FileManager.default.removeItem(at: url) }
        var tags = await read(url)
        if !keepDuration { tags.duration = nil }
        return tags
    }

    /// The top-level boxes of an MP4/M4A file found in `data` (type, offset, size; size 0 = to the end).
    static func mp4Boxes(_ data: Data) -> [(type: String, offset: Int, size: Int)] {
        let b = [UInt8](data)
        func uint(_ at: Int, _ n: Int) -> Int { (at..<at + n).reduce(0) { $0 << 8 | Int(b[$1]) } }
        var boxes: [(type: String, offset: Int, size: Int)] = []
        var off = 0
        while off + 8 <= b.count {
            var size = uint(off, 4)
            let type = String(bytes: b[off + 4..<off + 8], encoding: .ascii) ?? "????"
            if size == 1 {                       // 64-bit size follows
                guard off + 16 <= b.count else { break }
                size = uint(off + 8, 8)
            }
            boxes.append((type, off, size))
            guard size >= 8 else { break }       // 0 = runs to the end of the file
            off += size
        }
        return boxes
    }

    /// Size of an MP3's ID3v2 tag (header included), from its first 10 bytes; nil if there's none.
    static func id3TagSize(_ data: Data) -> Int? {
        guard data.count >= 10 else { return nil }
        let b = [UInt8](data.prefix(10))
        guard b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 else { return nil }   // "ID3"
        // Four "synchsafe" bytes: 7 bits each.
        let size = (Int(b[6] & 0x7F) << 21) | (Int(b[7] & 0x7F) << 14) | (Int(b[8] & 0x7F) << 7) | Int(b[9] & 0x7F)
        let footer = (b[5] & 0x10) != 0 ? 10 : 0
        return size + 10 + footer
    }

    private static func trackNumber(from item: AVMetadataItem) async -> Int? {
        if let n = try? await item.load(.numberValue)?.intValue, (1...999).contains(n) { return n }
        if let s = try? await item.load(.stringValue),
           let first = s.split(separator: "/").first,
           let n = Int(first.trimmingCharacters(in: .whitespaces)), (1...999).contains(n) { return n }
        // iTunes "trkn" is binary: 2 empty bytes, then the track number as 2 bytes.
        if let d = try? await item.load(.dataValue), d.count >= 4 {
            let b = [UInt8](d.prefix(4))
            let n = Int(b[2]) << 8 | Int(b[3])
            if (1...999).contains(n) { return n }
        }
        return nil
    }
}
