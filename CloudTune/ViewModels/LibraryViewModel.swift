import Foundation
import SwiftUI
import AVFoundation
import UIKit

@MainActor
final class LibraryViewModel: ObservableObject {
    // MARK: - Published state
    @Published private(set) var songs: [Song] = [] {
        didSet { songsVersion &+= 1 }
    }
    /// Changes whenever `songs` does; cheap for views to watch instead of comparing the whole array.
    @Published private(set) var songsVersion = 0
    @Published private(set) var savedFolders: [URL] = []
    /// Songs imported on their own (Import Songs), not through a folder. Played from where they are.
    @Published private(set) var importedFiles: [URL] = []
    /// Folders added from cloud services (Dropbox).
    @Published private(set) var cloudFolders: [CloudFolder] = []
    /// Songs removed from the library while their folder stays (restorable from Sources).
    @Published private(set) var hiddenSongs: [HiddenSong] = []
    private var hiddenIDs: Set<String> { Set(hiddenSongs.map(\.id)) }
    /// Folders (or single songs) CloudTune can't open any more, by bookmark key (their original path).
    @Published private(set) var unreachableSources: [String] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var albumMappings: [String: String] = [:]
    @Published private(set) var songMetadataCache: [String: SongMetadata] = [:]
    // Precomputed album buckets for fast UI
    @Published private(set) var albumBuckets: [AlbumBucket] = []

    struct AlbumBucket: Hashable, Identifiable {
        var id: String { album }
        let album: String
        let songIDs: [Song.ID]
        let repSongID: Song.ID?
    }
    @Published var selectedAlbumID: String?
    /// False until the library has been read at launch (so an empty library isn't shown too early).
    @Published private(set) var hasLoadedLibrary = false

    var albums: [String] {
        Set(songs.map { $0.album }).sorted()
    }

    var allSongs: [Song] { songs }

    // MARK: - Persistence
    // Every change writes only the songs it touched (see LibraryDatabase); nothing rewrites the whole library.
    private let db = LibraryDatabase.shared
    private let ioQueue = DispatchQueue(label: "LibraryIO", qos: .utility)

    private var pendingBucketsWork: DispatchWorkItem?

    private func scheduleRebuildAlbumBuckets(debounce seconds: TimeInterval = 0.5) {
        pendingBucketsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let snapshot = self.songs
            // Build off main thread
            let grouped = Dictionary(grouping: snapshot, by: { s in
                let name = s.album.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? "No Album" : name
            })
            var buckets: [AlbumBucket] = []
            buckets.reserveCapacity(grouped.count)
            for (name, songs) in grouped {
                buckets.append(AlbumBucket(album: name,
                                           songIDs: songs.map(\.id),
                                           repSongID: songs.first?.id))
            }
            buckets.sort { $0.album.localizedCaseInsensitiveCompare($1.album) == .orderedAscending }
            DispatchQueue.main.async { self.albumBuckets = buckets }
        }
        pendingBucketsWork = work
        ioQueue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    init() {
        albumMappings = AlbumMappingStore.load()
        CloudDownloads.shared.onDownloaded = { [weak self] song in await self?.readCloudTags(for: song) }

        Task { await loadLibraryOnLaunch() }
    }

    // MARK: - Container helpers

    private func currentContainerID() -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.path
        return docs.components(separatedBy: "/Application/").last?.components(separatedBy: "/").first ?? "unknown"
    }

    nonisolated private static func extractContainerID(from path: String) -> String? {
        return path.components(separatedBy: "/Application/").last?.components(separatedBy: "/").first
    }

    // MARK: - Launch

    #if DEBUG
    /// When the process started (for the launch-time log line).
    nonisolated static let processStart: Date = {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }()
    #endif

    func loadLibraryOnLaunch() async {
        // 1) Restore bookmarks: key (path when added) → where the folder lives now.
        let bookmarks = BookmarkStore.shared
        let restored = bookmarks.restoredFolders()
        let uniqueFolders = Dictionary(grouping: restored.values.filter { !Self.isSongFile($0) },
                                       by: { $0.standardizedFileURL.path })
            .compactMapValues { $0.first }
            .values
        savedFolders = Array(uniqueFolders)
        importedFiles = restored.values.filter(Self.isSongFile)
        unreachableSources = bookmarks.unresolvedKeys
        cleanUpLegacySidecarsOnce()

        // 2) Load from the database (importing the old JSON files the first time).
        //    Song paths are rebuilt from each folder's current location, so a moved
        //    app data folder (reinstall/update) no longer forces a full rescan.
        let db = self.db
        let allKeys = bookmarks.allKeys
        let stored = await Task.detached(priority: .userInitiated) {
            db.setFolderLocations(restored)
            db.importLegacyJSONIfNeeded(libraryURL: FilePersistence.libraryURL,
                                        playlistsURL: FilePersistence.playlistsURL,
                                        bookmarkKeys: allKeys)
            return db.fetchSongs()
        }.value
        cloudFolders = await Task.detached { db.fetchCloudFolders() }.value
        hiddenSongs = await Task.detached { db.fetchHiddenSongs() }.value

        if !stored.isEmpty {
            // 3) Fast start from the database, then drop anything whose file is gone (memory only).
            self.songs = stored
            #if DEBUG
            print("⏱ Library: \(stored.count) songs ready \(String(format: "%.2f", Date().timeIntervalSince(Self.processStart)))s after launch")
            #endif
            ArtworkThumbnails.shared.prewarm(stored.compactMap(\.artworkID))
            scheduleRebuildAlbumBuckets()
            // Dropbox songs whose tags haven't been read (added offline, or by an older version
            // that guessed track numbers from the album lookup): read them now. Once for all songs.
            let rereadKey = "cloud.tagsReread.v1"
            let rereadAll = !UserDefaults.standard.bool(forKey: rereadKey)
            readCloudTagsAhead(stored.filter { song in
                song.cloud != nil && (rereadAll || song.artist.isEmpty || song.trackNumber == 0)
            })
            UserDefaults.standard.set(true, forKey: rereadKey)
            hasLoadedLibrary = true
            _ = await pruneMissingFiles(updateDisk: false)
            startAlbumLookups()
        } else {
            // 4) Nothing stored yet: scan the restored folders.
            var loaded: [Song] = []
            var lookups: [(items: [OnlineLookup], folder: URL?)] = []
            for (key, folder) in restored {
                db.saveFolder(key: key, url: folder)
                if Self.isSongFile(folder) {
                    let scan = await SongLoader.scanFiles([folder])
                    for s in scan.songs { loaded.append(await enrich(song: s)) }
                    lookups.append((scan.needsLookup, nil))
                } else {
                    let result = await loadAndEnrichSongs(from: folder)
                    loaded.append(contentsOf: result.songs)
                    lookups.append((result.needsLookup, folder))
                }
            }
            self.songs = loaded
            scheduleRebuildAlbumBuckets()
            db.saveSongs(loaded)
            hasLoadedLibrary = true
            for l in lookups { startOnlineLookups(l.items, in: l.folder) }
            startAlbumLookups()
        }
    }

    // MARK: - Sorted / searched lists (done by the database)

    func songs(sortedBy sort: SongSortOption) async -> [Song] {
        let db = self.db
        let ids = await Task.detached(priority: .userInitiated) { db.songIDs(sortedBy: sort) }.value
        return songs(forIDs: ids, appendingMissing: true)
    }

    func searchSongs(_ query: String) async -> [Song] {
        let db = self.db
        let ids = await Task.detached(priority: .userInitiated) { db.searchSongIDs(query) }.value
        return songs(forIDs: ids, appendingMissing: false)
    }

    /// For song pickers (playlists): everything A–Z when the query is empty, otherwise search results.
    func pickerSongs(matching query: String) async -> [Song] {
        query.trimmingCharacters(in: .whitespaces).isEmpty
            ? await songs(sortedBy: .title)
            : await searchSongs(query)
    }

    /// Maps database IDs to the songs in memory (skipping ones pruned this session).
    /// `appendingMissing` adds any in-memory songs the database didn't return, so nothing vanishes from a full list.
    private func songs(forIDs ids: [String], appendingMissing: Bool) -> [Song] {
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result = ids.compactMap { byID[$0] }
        if appendingMissing, result.count < songs.count {
            let returned = Set(ids)
            result.append(contentsOf: songs.filter { !returned.contains($0.id) })
        }
        return result
    }

    // MARK: - Import / Scan

    func loadSongs(from folderURL: URL) async {
        await importAndEnrich(folderURL, addedByUser: false)   // a rescan: hidden songs stay hidden
    }

    /// Import a folder: songs appear as soon as their tags are read; songs with
    /// incomplete tags are then looked up online in the background and updated in place.
    // MARK: - Cloud folders (Dropbox)

    /// Adds a Dropbox folder's songs (those directly inside it, like local folders). Nothing is
    /// downloaded yet: songs download when played, then their tags are read. Returns how many were added.
    @discardableResult
    func addDropboxFolder(_ folder: DropboxEntry, files: [DropboxEntry]) -> Int {
        guard let path = folder.pathDisplay ?? folder.pathLower else { return 0 }
        let key = CloudFile.dropboxFolderKey(path: folder.pathLower ?? path)
        let cloudFolder = CloudFolder(key: key, name: folder.name.isEmpty ? "Dropbox" : folder.name,
                                      provider: "dropbox", path: path)

        // A folder named "Artist - Album" is a good start for files without tags.
        var folderArtist = ""
        var folderAlbum = cloudFolder.name
        let parts = cloudFolder.name.components(separatedBy: " - ")
        if parts.count == 2, !parts[0].trimmingCharacters(in: .whitespaces).isEmpty,
           !parts[1].trimmingCharacters(in: .whitespaces).isEmpty {
            folderArtist = parts[0].trimmingCharacters(in: .whitespaces)
            folderAlbum = parts[1].trimmingCharacters(in: .whitespaces)
        }

        // Adding the folder again on purpose brings back songs hidden from it.
        unhideSongs(inFolder: key)
        let existing = Set(songs.map(\.id))
        let added: [Song] = files.filter(\.isAudio).compactMap { file in
            let id = "dropbox:\(file.id)"
            guard !existing.contains(id), let filePath = file.pathDisplay ?? file.pathLower else { return nil }
            let cloud = CloudFile(provider: "dropbox", fileID: file.id, path: filePath, folderKey: key)
            // Until it's downloaded, all we know is the file name and folder.
            let stem = (file.name as NSString).deletingPathExtension
            let leading = Int(stem.prefix { $0.isNumber }) ?? 0      // "03 - Title" → track 3
            let track = (1...99).contains(leading) ? leading : 0
            var song = Song(id: id, title: SongTitle.cleaned(stem, artist: folderArtist, trackNumber: track),
                            artist: folderArtist, album: folderAlbum, duration: 0, url: cloud.localURL,
                            artworkID: SongLoader.defaultCoverArtworkID, cloud: cloud)
            song.trackNumber = track
            return song
        }

        if !cloudFolders.contains(cloudFolder) { cloudFolders.append(cloudFolder) }
        db.saveCloudFolder(cloudFolder)
        guard !added.isEmpty else { return 0 }
        songs.append(contentsOf: added)
        db.saveSongs(added)
        scheduleRebuildAlbumBuckets()
        readCloudTagsAhead(added)
        return added.count
    }

    /// Removes a cloud folder and its songs from the library, and deletes their downloaded copies.
    /// Nothing in the cloud is touched.
    func removeCloudFolder(_ folder: CloudFolder) {
        let removed = songs.filter { $0.cloud?.folderKey == folder.key }
        CloudDownloads.shared.removeDownloads(for: removed)
        let ids = Set(removed.map(\.id))
        songs.removeAll { ids.contains($0.id) }
        for id in ids { songMetadataCache.removeValue(forKey: id) }
        cloudFolders.removeAll { $0.key == folder.key }
        hiddenSongs.removeAll { $0.folderKey == folder.key }
        db.deleteFolder(key: folder.key)                // also forgets its hidden songs
        scheduleRebuildAlbumBuckets()
    }

    /// After a cloud song downloads: fill in what its tags know (title, artist, album, cover,
    /// length), then let the album lookup fill the rest.
    func readCloudTags(for song: Song) async {
        let tags = await FileTags.read(song.url)
        if await applyTags(tags, toSongID: song.id) { startAlbumLookups() }
    }

    /// Cloud songs still waiting for their tags to be read ahead (by song id).
    private var cloudTagQueue: [Song] = []
    private var cloudTagTask: Task<Void, Never>?

    /// Reads the tags of cloud songs from the start of each file (no full download), so a newly
    /// added folder shows its real titles, artist, album and cover, then looks up album details.
    func readCloudTagsAhead(_ list: [Song]) {
        let queued = Set(cloudTagQueue.map(\.id))
        cloudTagQueue += list.filter { $0.cloud != nil && !queued.contains($0.id) }
        guard cloudTagTask == nil, !cloudTagQueue.isEmpty else { return }
        cloudTagTask = Task { [weak self] in
            while let self, !self.cloudTagQueue.isEmpty {
                let batch = Array(self.cloudTagQueue.prefix(4))   // a few at a time
                self.cloudTagQueue.removeFirst(batch.count)
                let results = await withTaskGroup(of: (String, FileTags).self) { group in
                    for song in batch {
                        group.addTask { (song.id, await CloudDownloads.shared.readTagsAhead(song)) }
                    }
                    var out: [(String, FileTags)] = []
                    for await r in group { out.append(r) }
                    return out
                }
                for (id, tags) in results where !tags.isEmpty {
                    await self.applyTags(tags, toSongID: id)
                }
            }
            self?.cloudTagTask = nil
            self?.startAlbumLookups()
        }
    }

    /// Fills a song's details from its tags. Returns whether anything changed.
    @discardableResult
    private func applyTags(_ tags: FileTags, toSongID id: String) async -> Bool {
        var artworkID: String?
        if let art = tags.artwork {
            artworkID = await Task.detached { ArtworkStore.shared.save(art) }.value
        }
        guard let i = songs.firstIndex(where: { $0.id == id }) else { return false }
        var s = songs[i]
        if let artist = tags.artist { s.artist = artist }
        if let album = tags.album { s.album = album }
        if let track = tags.trackNumber {
            s.trackNumber = track
        } else if let path = s.cloud?.path {
            // No track tag: a file name like "03 - Song" is more reliable than an album-lookup guess.
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if let n = Int(stem.prefix { $0.isNumber }), (1...99).contains(n) { s.trackNumber = n }
        }
        if let title = tags.title { s.title = SongTitle.cleaned(title, artist: s.artist, trackNumber: s.trackNumber) }
        if let duration = tags.duration { s.duration = duration }
        if let artworkID { s.artworkID = artworkID }
        guard s != songs[i] else { return false }
        songs[i] = s
        songMetadataCache.removeValue(forKey: s.id)
        db.saveSongs([s])
        scheduleRebuildAlbumBuckets()
        return true
    }

    /// Forget folders/songs that can't be opened any more (their files aren't touched).
    func forgetUnreachableSources() {
        for key in unreachableSources {
            songs.removeAll { s in
                let path = BookmarkStore.normalizePath(s.url.path)
                return path == key || path.hasPrefix(key + "/")
            }
            db.deleteFolder(key: key)                     // also deletes its songs
            BookmarkStore.shared.removeBookmark(forFolderPath: key)
            albumMappings = albumMappings.filter { $0.key != key && !$0.key.hasPrefix(key + "/") }
        }
        AlbumMappingStore.save(albumMappings)
        unreachableSources = []
        scheduleRebuildAlbumBuckets()
    }

    /// Returns how many songs the folder had (0: nothing playable directly inside it).
    @discardableResult
    func importAndEnrich(_ folderURL: URL, addedByUser: Bool = true) async -> Int {
        // Re-adding a folder that couldn't be opened clears its warning.
        unreachableSources.removeAll { $0 == BookmarkStore.shared.key(forFolder: folderURL) }
        // Adding the folder again on purpose brings back songs hidden from it.
        if addedByUser { unhideSongs(inFolder: BookmarkStore.shared.key(forFolder: folderURL)) }
        let wasInLibrary = savedFolders.contains { $0.standardizedFileURL.path == folderURL.standardizedFileURL.path }
        let result = await loadAndEnrichSongs(from: folderURL)
        guard !result.songs.isEmpty else {
            // A newly picked folder with no songs isn't kept (the picker already saved it).
            if !wasInLibrary { BookmarkStore.shared.removeBookmark(forFolderPath: folderURL.path) }
            return 0
        }
        await appendSongs(result.songs, from: folderURL)
        BookmarkStore.shared.saveBookmark(forFolder: folderURL)
        startOnlineLookups(result.needsLookup, in: folderURL)
        return result.songs.count
    }

    /// Import songs the user picked one by one. Nothing is copied: like folders, CloudTune keeps
    /// permission to open each file where it is and plays it from there. Returns how many were added.
    @discardableResult
    func importFiles(_ urls: [URL]) async -> Int {
        let inLibrary = Set(songs.map { BookmarkStore.normalizePath($0.url.path) })
        let picked = urls.filter { Self.isSongFile($0) && !inLibrary.contains(BookmarkStore.normalizePath($0.path)) }
        guard !picked.isEmpty else { return 0 }

        // Picked files are readable only while their access is open: open it to save the
        // bookmark and read the tags, then close it (playback reopens it from the bookmark).
        let opened = picked.filter { $0.startAccessingSecurityScopedResource() }
        defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }
        for url in picked {
            BookmarkStore.shared.saveBookmark(forFolder: url)
            db.saveFolder(key: BookmarkStore.shared.key(forFolder: url), url: url)
        }

        let scan = await SongLoader.scanFiles(picked)
        var added: [Song] = []
        for s in scan.songs { added.append(await enrich(song: s)) }
        importedFiles.append(contentsOf: picked)

        songs.append(contentsOf: added)
        ArtworkThumbnails.shared.prewarm(added.compactMap(\.artworkID))
        db.saveSongs(added)
        scheduleRebuildAlbumBuckets()
        startOnlineLookups(scan.needsLookup, in: nil)
        return added.count
    }

    // MARK: - Removing songs and restoring them

    /// Whether this song was imported on its own (not as part of a folder).
    func isImportedOnItsOwn(_ song: Song) -> Bool {
        guard song.cloud == nil else { return false }
        let path = BookmarkStore.normalizePath(song.url.path)
        return importedFiles.contains { BookmarkStore.normalizePath($0.path) == path }
    }

    /// Removes songs from the library. Nothing is deleted from the phone or Dropbox:
    /// - songs imported on their own are forgotten;
    /// - when every song of a folder (local or Dropbox) is removed, the folder itself is removed,
    ///   so adding it again later brings everything back;
    /// - other songs from a folder are hidden, so they don't come back when the folder is
    ///   scanned again, and can be restored from Sources (or by adding the folder again).
    /// Downloaded copies of Dropbox songs are deleted to free space.
    func removeFromLibrary(_ list: [Song]) {
        let singles = list.filter(isImportedOnItsOwn)
        for song in singles { removeImportedFile(song.url) }

        // Whole folders: remove the folder rather than hiding each song.
        var handled = Set(singles.map(\.id))
        let removing = Set(list.map(\.id))
        let wholeCloud = cloudFolders.filter { folder in
            let ids = songs(inCloudFolder: folder).map(\.id)
            return !ids.isEmpty && ids.allSatisfy(removing.contains)
        }
        let wholeLocal = savedFolders.filter { folder in
            let ids = songs(in: folder).map(\.id)
            return !ids.isEmpty && ids.allSatisfy(removing.contains)
        }
        for folder in wholeCloud {
            handled.formUnion(songs(inCloudFolder: folder).map(\.id))
            removeCloudFolder(folder)
        }
        for folder in wholeLocal {
            handled.formUnion(songs(in: folder).map(\.id))
            removeFolder(folder)
        }

        let toHide = list.filter { !handled.contains($0.id) }
        guard !toHide.isEmpty else { return }
        CloudDownloads.shared.removeDownloads(for: toHide)
        let ids = Set(toHide.map(\.id))
        songs.removeAll { ids.contains($0.id) }
        for id in ids { songMetadataCache.removeValue(forKey: id) }
        let now = Date()
        hiddenSongs.insert(contentsOf: toHide.map { HiddenSong(song: $0, folderKey: folderKey(of: $0), hiddenAt: now) }, at: 0)
        db.hideSongs(toHide)
        scheduleRebuildAlbumBuckets()
    }

    /// Forgets the hidden songs of a folder the user is adding again (they're added from the folder).
    private func unhideSongs(inFolder key: String) {
        let ids = hiddenSongs.filter { $0.folderKey == key }.map(\.id)
        guard !ids.isEmpty else { return }
        hiddenSongs.removeAll { $0.folderKey == key }
        db.unhideSongs(ids: ids)
    }

    /// Puts hidden songs back in the library.
    func restore(_ hidden: [HiddenSong]) {
        guard !hidden.isEmpty else { return }
        let ids = Set(hidden.map(\.id))
        hiddenSongs.removeAll { ids.contains($0.id) }
        db.unhideSongs(ids: Array(ids))
        let inLibrary = Set(songs.map(\.id))
        let back = hidden.map(\.song).filter { !inLibrary.contains($0.id) }
        songs.append(contentsOf: back)
        db.saveSongs(back)
        scheduleRebuildAlbumBuckets()
    }

    /// The library folder a song belongs to (Dropbox folder key or local bookmark key).
    private func folderKey(of song: Song) -> String? {
        if let cloud = song.cloud { return cloud.folderKey }
        let path = BookmarkStore.normalizePath(song.url.path)
        let folder = savedFolders
            .filter { let base = BookmarkStore.normalizePath($0.path); return path.hasPrefix(base + "/") }
            .max { $0.path.count < $1.path.count }
        return folder.map { BookmarkStore.shared.key(forFolder: $0) }
    }

    /// Songs of a Dropbox folder in the library.
    func songs(inCloudFolder folder: CloudFolder) -> [Song] {
        songs.filter { $0.cloud?.folderKey == folder.key }
    }

    /// Remove a song that was imported on its own (the file itself is untouched).
    func removeImportedFile(_ url: URL) {
        let target = BookmarkStore.normalizePath(url.path)
        let removed = songs.filter { BookmarkStore.normalizePath($0.url.path) == target }
        songs.removeAll { BookmarkStore.normalizePath($0.url.path) == target }
        for s in removed { songMetadataCache.removeValue(forKey: s.id) }
        importedFiles.removeAll { BookmarkStore.normalizePath($0.path) == target }

        db.deleteSongs(ids: removed.map(\.id))
        db.deleteFolder(key: BookmarkStore.shared.key(forFolder: url))
        BookmarkStore.shared.removeBookmark(forFolderPath: url.path)
        scheduleRebuildAlbumBuckets()
    }

    /// A bookmarked audio file (imported on its own) rather than a folder.
    nonisolated static func isSongFile(_ url: URL) -> Bool {
        !url.hasDirectoryPath && SongLoader.allowedExtensions.contains(url.pathExtension.lowercased())
    }

    typealias OnlineLookup = (raw: Song, shown: Song)

    /// Fast, offline part of import (tags + cleanup + album naming). Never touches the network.
    private func loadAndEnrichSongs(from folderURL: URL) async -> (songs: [Song], needsLookup: [OnlineLookup]) {
        let scan = await SongLoader.scanLocal(from: folderURL)
        guard !scan.songs.isEmpty else { return ([], []) }

        var cleaned: [Song] = []
        cleaned.reserveCapacity(scan.songs.count)
        for s in scan.songs { cleaned.append(await enrich(song: s)) }

        // Pick an album name per folder (the picked folder and each subfolder with songs, e.g.
        // Artist/Album/…), save it, and rewrite the songs' album so grouping is stable.
        var named: [Song] = []
        named.reserveCapacity(cleaned.count)
        for (dir, group) in Self.groupedByFolder(cleaned) {
            let name = resolveFinalAlbumName(from: group, folderURL: dir)
            albumMappings[dir.path] = name
            named.append(contentsOf: renameSongs(group, withAlbumName: name))
        }
        AlbumMappingStore.save(albumMappings)
        let order = Dictionary(uniqueKeysWithValues: cleaned.enumerated().map { ($1.id, $0) })
        named.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        return (named, scan.needsLookup)
    }

    /// Songs grouped by the folder that directly holds them.
    nonisolated static func groupedByFolder(_ songs: [Song]) -> [(URL, [Song])] {
        Dictionary(grouping: songs) { $0.url.deletingLastPathComponent().standardizedFileURL }
            .map { ($0.key, $0.value) }
    }

    /// Slow, online part of import. Runs one song at a time (MusicBrainz allows ~1 request/sec)
    /// and updates each song in the library as its result arrives.
    /// - folderURL: the imported folder, so its album name can be re-picked afterwards; nil for single songs.
    private func startOnlineLookups(_ items: [OnlineLookup], in folderURL: URL?) {
        guard !items.isEmpty else { startAlbumLookups(); return }
        Task { [weak self] in
            var found: [Song] = []
            for item in items {
                let improved = await SongLoader.lookUpOnline(raw: item.raw, shown: item.shown)
                guard let self else { return }
                let cleaned = await self.enrich(song: improved)
                found.append(cleaned)
                self.applyLookup(cleaned)
            }
            if let folderURL { self?.refreshAlbumName(for: folderURL, using: found) }
            self?.startAlbumLookups()
        }
    }

    // MARK: - Album details (year, genre, cover, track numbers, album-name-as-artist tags)

    private var albumLookupTask: Task<Void, Never>?
    private var albumLookupRequested = false

    /// Looks up albums that are missing details, one at a time in the background.
    /// Safe to call often: if a pass is running, one more pass runs after it.
    func startAlbumLookups() {
        guard albumLookupTask == nil else { albumLookupRequested = true; return }
        albumLookupTask = Task { [weak self] in
            await self?.runAlbumLookups()
            guard let self else { return }
            self.albumLookupTask = nil
            if self.albumLookupRequested {
                self.albumLookupRequested = false
                self.startAlbumLookups()
            }
        }
    }

    private func runAlbumLookups() async {
        let db = self.db
        let defaultID = SongLoader.defaultCoverArtworkID
        for group in AlbumLookup.groups(in: songs, defaultArtworkID: defaultID) {
            if Task.isCancelled { return }
            let key = AlbumLookup.key(album: group.album, artist: group.artist)

            // Use the saved result when there is one; search again only for albums
            // not found last time, and only once they're old enough to retry.
            var info = await Task.detached { db.albumInfo(key: key) }.value
            if info == nil || (!info!.found && Date().timeIntervalSince(info!.checkedAt) > AlbumLookup.retryNotFoundAfter) {
                guard let fresh = await AlbumLookup.lookUp(album: group.album, artist: group.artist,
                                                           songCount: group.songIDs.count) else {
                    print("💿 Album lookup failed (will retry later): \(group.album)")
                    continue
                }
                db.saveAlbumInfo(fresh)
                info = fresh
                print(fresh.found
                      ? "💿 Album found: \(group.album) → \(fresh.title ?? "?") (\(fresh.year ?? "no year"), \(fresh.genre ?? "no genre"))"
                      : "💿 Album not found: \(group.album) — \(group.artist)")
            }
            guard let info, info.found else { continue }

            var coverID: String?
            if group.needsCover, let data = await AlbumLookup.coverArt(for: info) {
                coverID = await Task.detached { ArtworkStore.shared.save(data) }.value
            }
            applyAlbumInfo(info, coverID: coverID, to: group)
        }
    }

    private func applyAlbumInfo(_ info: AlbumInfo, coverID: String?, to group: AlbumLookup.Group) {
        let ids = Set(group.songIDs)
        var updated = songs
        var changed: [Song] = []
        for i in updated.indices where ids.contains(updated[i].id) {
            let filled = AlbumLookup.apply(info, to: updated[i], album: group.album,
                                           coverID: coverID, defaultArtworkID: SongLoader.defaultCoverArtworkID)
            if filled != updated[i] {
                updated[i] = filled
                changed.append(filled)
            }
        }
        guard !changed.isEmpty else { return }

        songs = updated   // one update for the whole album
        for s in changed { songMetadataCache.removeValue(forKey: s.id) }  // rows read the song itself again
        db.saveSongs(changed)
        if let coverID { ArtworkThumbnails.shared.prewarm([coverID]) }
        scheduleRebuildAlbumBuckets()
        print("💿 Album details applied: \(group.album) — \(changed.count) song\(changed.count == 1 ? "" : "s") updated")
    }

    /// Swap in an improved song, keeping its current album so album groups don't flicker mid-import.
    private func applyLookup(_ improved: Song) {
        guard let i = songs.firstIndex(where: { $0.id == improved.id }) else { return }
        var updated = improved
        updated.album = songs[i].album
        guard updated != songs[i] else { return }
        songs[i] = updated
        db.saveSongs([updated])
        scheduleRebuildAlbumBuckets()
    }

    /// After all lookups for a folder finish, re-pick the album names (the folder's and each
    /// subfolder's) now that online results are in.
    private func refreshAlbumName(for folderURL: URL, using found: [Song]) {
        for (dir, _) in Self.groupedByFolder(found) {
            refreshAlbumName(forAlbumFolder: dir, using: found)
        }
    }

    private func refreshAlbumName(forAlbumFolder folderURL: URL, using found: [Song]) {
        let foundByID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let folderPath = folderURL.standardizedFileURL.path
        // Only songs directly in this folder (a subfolder is its own album).
        let isInFolder: (Song) -> Bool = { $0.url.deletingLastPathComponent().standardizedFileURL.path == folderPath }
        let folderSongs = songs.filter(isInFolder)
        guard !folderSongs.isEmpty else { return }

        let candidates = folderSongs.map { foundByID[$0.id] ?? $0 }
        let name = resolveFinalAlbumName(from: candidates, folderURL: folderURL)
        guard name != albumMappings[folderURL.path] else { return }

        print("🏷️ Album name for \(folderURL.lastPathComponent) updated → \(name)")
        albumMappings[folderURL.path] = name
        AlbumMappingStore.save(albumMappings)
        var renamed: [Song] = []
        for i in songs.indices where isInFolder(songs[i]) {
            songs[i].album = name
            renamed.append(songs[i])
        }
        db.saveSongs(renamed)
        scheduleRebuildAlbumBuckets()
    }

    private func enrich(song: Song) async -> Song {
        let meta = await SongMetadataManager.shared.enrichMetadata(for: song)
        songMetadataCache[song.id] = meta

        let cleanArtist = !meta.artist.isEmpty ? meta.artist : song.artist
        let cleanAlbum  = !meta.album.isEmpty  ? meta.album  : song.album
        let cleanGenre  = meta.genre?.isEmpty == false ? meta.genre : song.genre
        let cleanYear   = meta.year ?? song.year
        let cleanTrack  = meta.trackNumber ?? song.trackNumber
        let cleanDisc   = meta.discNumber ?? song.discNumber

        return Song(
            id: song.id,
            title: meta.title,
            artist: cleanArtist,
            album: cleanAlbum,
            duration: song.duration,
            url: song.url,
            artworkID: song.artworkID,
            musicBrainzReleaseID: song.musicBrainzReleaseID,
            genre: cleanGenre ?? song.genre,
            year: cleanYear,
            trackNumber: cleanTrack,
            discNumber: cleanDisc
        )
    }

    private func resolveFinalAlbumName(from songs: [Song], folderURL: URL) -> String {
        // Pick most common non-empty, non-unknown album name; else default to folder name
        let trimmed = songs.map { $0.album.trimmingCharacters(in: .whitespacesAndNewlines) }
        let counts = Dictionary(grouping: trimmed, by: { $0 })
            .mapValues(\.count)
            .filter { !$0.key.isEmpty && $0.key.lowercased() != "unknown album" && $0.key.lowercased() != "no album" }

        if let (winner, n) = counts.max(by: { $0.value < $1.value }),
           Double(n) / Double(songs.count) >= 0.4 {
            return winner
        }
        return folderURL.lastPathComponent
    }
    

    private func appendSongs(_ newSongs: [Song], from folderURL: URL) async {
        // Keep folder list in sync (no duplicate paths)
        let normalizedPath = folderURL.standardizedFileURL.path
        let existingPaths = Set(savedFolders.map { $0.standardizedFileURL.path })
        if !existingPaths.contains(normalizedPath) {
            savedFolders.append(folderURL.standardizedFileURL)
        }
        db.saveFolder(key: BookmarkStore.shared.key(forFolder: folderURL), url: folderURL)

        // De-dup by URL, append, persist just the new songs
        let existingURLs = Set(songs.map { $0.url })
        let hidden = hiddenIDs                                   // removed songs stay removed
        let filtered = newSongs.filter { !existingURLs.contains($0.url) && !hidden.contains($0.id) }
        if !filtered.isEmpty {
            self.songs.append(contentsOf: filtered)
            ArtworkThumbnails.shared.prewarm(filtered.compactMap(\.artworkID))
            db.saveSongs(filtered)
            scheduleRebuildAlbumBuckets()
        }
    }

    // MARK: - Removal / Pruning

    /// User removed a folder: drop songs under that path and clear mapping/bookmark.
    func removeFolder(_ folder: URL) {
        let target = folder.standardizedFileURL.path
        let fm = FileManager.default

        // Remove this folder's songs (not those of another imported folder inside it).
        let removed = songs(in: folder)
        for s in removed { deleteSidecarsIfPresent(for: s.url, fm: fm) }
        let removedIDs = Set(removed.map(\.id))

        songs.removeAll { removedIDs.contains($0.id) }
        savedFolders.removeAll { $0.standardizedFileURL.path == target }

        // Drop caches for removed songs
        for s in removed { songMetadataCache.removeValue(forKey: s.id) }

        // Clean persistence
        db.deleteSongs(ids: removed.map(\.id))
        let folderKey = BookmarkStore.shared.key(forFolder: folder)
        hiddenSongs.removeAll { $0.folderKey == folderKey }
        db.deleteFolder(key: folderKey)                 // also forgets its hidden songs
        BookmarkStore.shared.removeBookmark(forFolderPath: folder.path)
        let mappingKey = folder.standardizedFileURL.path
        albumMappings = albumMappings.filter { $0.key != mappingKey && $0.key != folder.path && !$0.key.hasPrefix(mappingKey + "/") }
        AlbumMappingStore.save(albumMappings)
        scheduleRebuildAlbumBuckets()
    }

    /// One-tap “Force Remove Missing Files”: removes any song whose file cannot be found/resolved
    /// OR whose URL belongs to a different app container.
    @discardableResult
    func pruneMissingFiles(updateDisk: Bool = true) async -> Int {
        let snapshot = songs.filter { $0.cloud == nil }   // cloud songs live in the cloud until downloaded
        let myContainer = currentContainerID()

        // File checks run off the main thread; the library itself is only changed on the main actor.
        let removed: [(id: Song.ID, url: URL)] = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var missing: [(id: Song.ID, url: URL)] = []
            for s in snapshot {
                let url = s.url.standardizedFileURL
                let container = Self.extractContainerID(from: url.path)
                let isForeign = container.map { !$0.isEmpty && $0 != myContainer } ?? false
                if isForeign || !fm.fileExists(atPath: url.path) {
                    missing.append((s.id, url))
                }
            }
            for item in missing { LegacySidecars.remove(for: item.url, fileManager: fm) }
            return missing
        }.value

        guard !removed.isEmpty else { return 0 }
        // Remove by ID, so songs imported while this ran are kept.
        let removedIDs = Set(removed.map(\.id))
        songs.removeAll { removedIDs.contains($0.id) }
        for id in removedIDs { songMetadataCache.removeValue(forKey: id) }
        scheduleRebuildAlbumBuckets()
        if updateDisk { db.deleteSongs(ids: Array(removedIDs)) }
        return removedIDs.count
    }

    /// Also useful if an entire album is “ghosted”: removes any album group with zero existing files.
    func forceRemoveStaleAlbums() async {
        // Group by album; if all songs in a group are missing, remove all of them.
        let fm = FileManager.default
        let grouped = Dictionary(grouping: songs.filter { $0.cloud == nil }, by: \.album)

        var idsToRemove = Set<Song.ID>()
        for (_, group) in grouped {
            let missingCount = group.filter { !fm.fileExists(atPath: $0.url.path) }.count
            if missingCount == group.count {
                for s in group { idsToRemove.insert(s.id) }
            }
        }

        guard !idsToRemove.isEmpty else { return }
        self.songs.removeAll { idsToRemove.contains($0.id) }
        for id in idsToRemove { self.songMetadataCache.removeValue(forKey: id) }
        db.deleteSongs(ids: Array(idsToRemove))
        scheduleRebuildAlbumBuckets()
    }

    // MARK: - Thumbnails
    /// Cover thumbnail for a song (shared by every song with the same artwork). Nil if it has none.
    func thumbnailFor(song: Song, side: CGSize) async -> UIImage? {
        guard let id = song.artworkID else { return nil }
        return await ArtworkThumbnails.shared.thumbnail(for: id)
    }

    // MARK: - Helpers

    func isMetadataIncomplete(_ songs: [Song]) -> Bool {
        guard songs.count > 1 else { return false }
        let names = Set(songs.map { $0.album.trimmingCharacters(in: .whitespacesAndNewlines) })
        let hasUnknowns = names.contains("No Album") || names.contains("Unknown Album")
        return names.count > 1 || hasUnknowns
    }

    private func renameSongs(_ songs: [Song], withAlbumName albumName: String) -> [Song] {
        // Copy-and-modify keeps every other field (MusicBrainz ID, link, tags) intact.
        songs.map { var s = $0; s.album = albumName; return s }
    }

    /// Delete the `.metadata` JSON an older version wrote for this song (only if CloudTune wrote it).
    /// Never deletes images or anything else in the user's folder.
    private func deleteSidecarsIfPresent(for url: URL, fm: FileManager) {
        LegacySidecars.remove(for: url, fileManager: fm)
    }

    /// One-time: remove `.metadata` files older versions wrote into the user's music folders.
    private func cleanUpLegacySidecarsOnce() {
        let key = "cleanup.legacySidecars.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let folders = savedFolders
        Task.detached(priority: .background) {
            let removed = folders.reduce(0) { $0 + LegacySidecars.cleanUp(in: $1) }
            if removed > 0 { print("🧹 Removed \(removed) old .metadata files from music folders") }
            UserDefaults.standard.set(true, forKey: key)
        }
    }
}

// MARK: - Small utilities
extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        var result: [[Element]] = []
        result.reserveCapacity((count + size - 1) / size)
        var idx = startIndex
        while idx < endIndex {
            let next = index(idx, offsetBy: size, limitedBy: endIndex) ?? endIndex
            result.append(Array(self[idx..<next]))
            idx = next
        }
        return result
    }
}

// LibraryViewModel.swift
extension LibraryViewModel {
    /// Songs of an imported folder. A song in a folder that's inside another imported folder
    /// belongs to the inner one only.
    func songs(in folder: URL) -> [Song] {
        let target = folder.standardizedFileURL.path
        let folders = savedFolders.map { $0.standardizedFileURL.path }
        return songs.filter { $0.cloud == nil && Self.owningFolder(ofPath: $0.url.standardizedFileURL.path, among: folders) == target }
    }

    /// The closest of `folders` (standardized paths) that contains `path`.
    nonisolated static func owningFolder(ofPath path: String, among folders: [String]) -> String? {
        folders.filter { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
            .max { $0.count < $1.count }
    }
}
