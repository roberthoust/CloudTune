import Foundation
import AVFoundation
import UIKit

class SongLoader {
    static let allowedExtensions = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "flac"]
    static let imageExtensions   = ["jpg", "jpeg", "png", "webp"]

    /// Result of the fast, offline import pass.
    struct LocalScan {
        /// Ready to show right away: tags + folder/filename cleanup, artwork filled in.
        var songs: [Song]
        /// Songs whose tags had gaps; look these up online in the background with `lookUpOnline`.
        /// Each entry pairs the untouched file tags (`raw`) with the song we're showing (`shown`).
        var needsLookup: [(raw: Song, shown: Song)]
    }

    /// Fast import: read tags from every audio file in a folder and its subfolders (several at
    /// once), no network. Each subfolder can have its own cover image (cover.jpg, folder.png…).
    /// NOTE: Security scope is managed by the caller (FolderPicker + SecurityScopeKeeper).
    static func scanLocal(from folderURL: URL) async -> LocalScan {
        // ❗️Do NOT open/close security scope here — it’s kept alive by the caller.
        let files = listFiles(in: folderURL)
        let audioFiles = files.filter { allowedExtensions.contains($0.pathExtension.lowercased()) }
        guard !audioFiles.isEmpty else {
            print("⚠️ No songs in \(folderURL.lastPathComponent)")
            return LocalScan(songs: [], needsLookup: [])
        }

        // Fallback cover per folder, from an image in it; stored once, shared by its songs.
        let byFolder = Dictionary(grouping: files) { $0.deletingLastPathComponent().standardizedFileURL.path }
        var coverIDs: [String: String] = [:]
        for (dir, dirFiles) in byFolder where dirFiles.contains(where: { allowedExtensions.contains($0.pathExtension.lowercased()) }) {
            if let data = bestAlbumArtwork(in: dirFiles) { coverIDs[dir] = ArtworkStore.shared.save(data) }
        }
        let scan = await scan(audioFiles, root: folderURL) { url in
            coverIDs[url.deletingLastPathComponent().standardizedFileURL.path] ?? defaultCoverArtworkID
        }
        print("⚡️ Scanned \(scan.songs.count) songs in \(folderURL.lastPathComponent) (\(byFolder.count) folders) — \(scan.needsLookup.count) need an online lookup")
        return scan
    }

    /// Every visible file in a folder and its subfolders (up to 8 levels deep; packages skipped).
    static func listFiles(in folderURL: URL, maxDepth: Int = 8) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            print("⚠️ Could not read folder: \(folderURL)")
            return []
        }
        var files: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                if enumerator.level >= maxDepth { enumerator.skipDescendants() }
            } else {
                files.append(url)
            }
        }
        // Stable order: by folder, then file name (the enumerator's order isn't guaranteed).
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Reads songs the user picked one by one (no folder access, so no folder cover image to fall back on).
    static func scanFiles(_ urls: [URL]) async -> LocalScan {
        let audioFiles = urls.filter { allowedExtensions.contains($0.pathExtension.lowercased()) }
        return await scan(audioFiles, root: nil) { _ in defaultCoverArtworkID }
    }

    /// - root: the folder the user picked, so songs in Artist/Album subfolders can take the
    ///   artist from the folder name when their tags have none.
    private static func scan(_ audioFiles: [URL], root: URL?, fallbackArtworkID: (URL) -> String?) async -> LocalScan {

        // Read tags with limited parallelism (file I/O bound; too many at once just thrashes).
        let maxConcurrent = 4
        var results = [(raw: Song, local: Song)?](repeating: nil, count: audioFiles.count)
        await withTaskGroup(of: (Int, Song, Song).self) { group in
            var next = 0
            func addNext() {
                guard next < audioFiles.count else { return }
                let i = next, url = audioFiles[i]
                next += 1
                group.addTask {
                    let raw = await extractMetadata(from: url, root: root)
                    return (i, raw, await MetadataEnricher.enrichLocal(raw))
                }
            }
            for _ in 0..<min(maxConcurrent, audioFiles.count) { addNext() }
            for await (i, raw, local) in group {
                results[i] = (raw, local)
                addNext()
            }
        }

        var scan = LocalScan(songs: [], needsLookup: [])
        for case let (raw, local)? in results {
            var song = local
            if song.artworkID == nil { song.artworkID = fallbackArtworkID(song.url) }
            if song.album.isEmpty  { song.album  = raw.album }
            if song.artist.isEmpty { song.artist = raw.artist }
            if song.title.isEmpty  { song.title  = raw.title }
            scan.songs.append(song)
            if MetadataEnricher.needsOnlineLookup(local) { scan.needsLookup.append((raw, song)) }
        }
        return scan
    }

    /// Slow path for one song: MusicBrainz / Cover Art Archive / Deezer. Rate-limited; run in the background.
    /// Returns the improved song, keeping `shown`'s ID and artwork unless real cover art was found.
    static func lookUpOnline(raw: Song, shown: Song) async -> Song {
        guard var enriched = try? await MetadataEnricher.enrich(raw) else { return shown }

        // Raw had no embedded art: try the release's cover, else keep the cover we already show.
        if enriched.artworkID == nil {
            if let apiArtwork = try? await MetadataEnricher.fetchArtwork(for: enriched) {
                enriched.artwork = apiArtwork
            } else {
                enriched.artworkID = shown.artworkID
            }
        }

        // Never replace good values with blanks.
        if enriched.album.isEmpty  { enriched.album  = shown.album }
        if enriched.artist.isEmpty { enriched.artist = shown.artist }
        if enriched.title.isEmpty  { enriched.title  = shown.title }
        print("✨ Online lookup: '\(enriched.title)' — \(enriched.artist) / \(enriched.album) (MBID \(enriched.musicBrainzReleaseID ?? "none"))")
        return enriched
    }

    // MARK: - Helpers

    /// Pick the best image to use as fallback album cover.
    private static func bestAlbumArtwork(in files: [URL]) -> Data? {
        let images = files.filter { imageExtensions.contains($0.pathExtension.lowercased()) }

        let scored = images.map { url -> (URL, Int) in
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            var score = 0

            if ["cover", "folder", "front", "album"].contains(where: { name.contains($0) }) {
                score = 100
            } else if name.contains("thumb") || name.hasPrefix("_") || name.hasPrefix(".") {
                score = 0
            } else {
                score = 50
            }

            return (url, score)
        }

        return scored
            .sorted { $0.1 > $1.1 }
            .first
            .flatMap { try? Data(contentsOf: $0.0) }
    }
    /// Encoded once — re-encoding the PNG for every song was a noticeable cost on large imports.
    private static let defaultCoverData: Data? = UIImage(named: "DefaultCover")?.pngData()
    /// Artwork ID of the placeholder cover given to songs that have no art of their own.
    static let defaultCoverArtworkID: String? = defaultCoverData.map { ArtworkStore.shared.save($0) }

    /// Reads a file's tags (title, artist, album, cover, genre, track number, duration),
    /// with fallbacks from the file and folder names.
    /// - root: the picked folder; for a song at Artist/Album/song.mp3 under it, a missing artist
    ///   falls back to "Artist" (otherwise to the song's own folder name, as before).
    static func extractMetadata(from fileURL: URL, root: URL? = nil) async -> Song {
        let asset = AVURLAsset(url: fileURL)
        let filename = fileURL.deletingPathExtension().lastPathComponent
        let folderURL = fileURL.deletingLastPathComponent()
        var folderName = folderURL.lastPathComponent
        if let root {
            let rootPath = root.standardizedFileURL.path
            let parent = folderURL.deletingLastPathComponent()
            if folderURL.standardizedFileURL.path != rootPath,
               parent.standardizedFileURL.path.hasPrefix(rootPath) {
                folderName = parent.lastPathComponent      // Artist/Album/song → "Artist"
            }
        }

        var title = filename
        var artist: String? = nil
        var album: String? = nil
        var artworkData: Data? = nil
        var genre: String? = nil
        var trackNumber: Int? = nil

        let (durationTime, common, formats) = (try? await asset.load(.duration, .commonMetadata, .availableMetadataFormats))
            ?? (.zero, [], [])
        let duration = durationTime.isNumeric ? CMTimeGetSeconds(durationTime) : 0

        // Common tag pass
        for meta in common {
            switch meta.commonKey?.rawValue {
            case "title":
                title = (try? await meta.load(.stringValue)) ?? nil ?? title
            case "artist":
                artist = (try? await meta.load(.stringValue)) ?? nil
            case "albumName":
                album = ((try? await meta.load(.stringValue)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines)
            case "artwork":
                artworkData = (try? await meta.load(.dataValue)) ?? nil
            case "genre":
                genre = (try? await meta.load(.stringValue)) ?? nil
            case "trackNumber":
                trackNumber = await parseTrack(meta)
            default:
                break
            }
        }

        // Strict fallback: only accept track numbers from known keys/IDs
        if trackNumber == nil {
            let allowedIDs: Set<String> = [
                AVMetadataIdentifier.id3MetadataTrackNumber.rawValue,   // "TRCK"
                AVMetadataIdentifier.iTunesMetadataTrackNumber.rawValue // "trkn"
            ]
            outer: for format in formats {
                let items = (try? await asset.loadMetadata(for: format)) ?? []
                for item in items {
                    let isCommonTrack = (item.commonKey?.rawValue == "trackNumber")
                    let isAllowedID = item.identifier.map { allowedIDs.contains($0.rawValue) } ?? false
                    guard isCommonTrack || isAllowedID else { continue }
                    if let n = await parseTrack(item) {
                        trackNumber = n
                        break outer
                    }
                }
            }
        }

        // Filename rescue (e.g., "01 - Title", "1. Title", "01_Title")
        if trackNumber == nil {
            let leadingDigits = filename.prefix { $0.isNumber }
            if let n = Int(leadingDigits), (1...99).contains(n) {
                trackNumber = n
            }
        }

        // Fallback for FLAC (or bad metadata): "Artist - Title"
        if (artist == nil || artist!.isEmpty), fileURL.pathExtension.lowercased() == "flac" {
            let components = filename.components(separatedBy: " - ")
            if components.count == 2 {
                artist = components[0].trimmingCharacters(in: .whitespaces)
                title  = components[1].trimmingCharacters(in: .whitespaces)
            }
        }

        return Song(
            id: Song.generateStableID(from: fileURL),
            title: title,
            artist: artist?.isEmpty == false ? artist! : folderName,
            album: album?.isEmpty == false ? album! : "No Album",
            duration: duration,
            url: fileURL,
            artwork: artworkData,
            genre: genre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            trackNumber: trackNumber ?? 0
        )
    }

    /// A track number (1–99) from a tag: a number, or text like "3", "3/12", "3 of 12".
    private static func parseTrack(_ item: AVMetadataItem) async -> Int? {
        if let n = ((try? await item.load(.numberValue)) ?? nil)?.intValue, (1...99).contains(n) { return n }
        if let s = (try? await item.load(.stringValue)) ?? nil {
            let cleaned = s.replacingOccurrences(of: "of", with: "/")
            let first = cleaned
                .components(separatedBy: CharacterSet(charactersIn: "/ -_"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let n = Int(first), (1...99).contains(n) { return n }
        }
        return nil
    }
}
