//
//  CloudTuneTests.swift
//  CloudTuneTests
//
//  Created by Robert Houst on 7/17/25.
//

import AVFoundation
import Foundation
import GRDB
import Testing
import UIKit
@testable import CloudTune

struct CloudTuneTests {

    @Test func legacyArtworkMigratesOutOfLibraryJSON() throws {
        let art = Data((0..<4096).map { UInt8($0 % 251) })
        let legacyJSON = """
        [{"id":"abc","title":"T","artist":"A","album":"Al","duration":1.5,
          "url":"file:///tmp/song.mp3","artwork":"\(art.base64EncodedString())"}]
        """

        let songs = try JSONDecoder().decode([Song].self, from: Data(legacyJSON.utf8))
        let song = try #require(songs.first)

        // Bytes moved into ArtworkStore and are still readable through `artwork`.
        #expect(song.artworkID != nil)
        #expect(song.artwork == art)

        // Re-saving writes only the ID, never the image bytes.
        let reencoded = String(decoding: try JSONEncoder().encode(songs), as: UTF8.self)
        #expect(reencoded.contains("\"artworkID\""))
        #expect(!reencoded.contains("\"artwork\":"))

        // Round trip keeps the reference.
        let decodedAgain = try JSONDecoder().decode([Song].self, from: Data(reencoded.utf8))
        #expect(decodedAgain.first?.artwork == art)
    }

    @Test func scanLocalReadsFolderWithoutNetwork() async throws {
        // A folder with three untagged WAV files.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScanTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        for name in ["01 First", "02 Second", "03 Third"] {
            let url = folder.appendingPathComponent(name).appendingPathExtension("wav")
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410)!
            buffer.frameLength = 4410 // 0.1 s of silence
            try file.write(from: buffer)
        }

        let scan = await SongLoader.scanLocal(from: folder)

        #expect(scan.songs.count == 3)
        #expect(Set(scan.songs.map(\.trackNumber)) == [1, 2, 3])
        #expect(scan.songs.allSatisfy { $0.artworkID != nil })   // default cover filled in
        // Folder-name hints fill the missing album/artist offline, so nothing needs the network.
        #expect(scan.needsLookup.isEmpty)
        #expect(scan.songs.allSatisfy { !MetadataEnricher.needsOnlineLookup($0) })
        // Nothing was written into the music folder (no .metadata sidecars during the fast pass).
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".metadata").path))
    }

    @Test func scanLocalReadsSubfoldersWithTheirOwnCovers() async throws {
        // Music/ArtistA/Album One/{01,02}.wav + cover.png, Music/ArtistB/Album Two/01.wav, Music/loose.wav
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SubfolderTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let albumOne = root.appendingPathComponent("ArtistA/Album One", isDirectory: true)
        let albumTwo = root.appendingPathComponent("ArtistB/Album Two", isDirectory: true)
        let hidden = root.appendingPathComponent(".hidden", isDirectory: true)
        for dir in [albumOne, albumTwo, hidden] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        func writeSong(_ url: URL) throws {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410)!
            buffer.frameLength = 4410
            try file.write(from: buffer)
        }
        try writeSong(albumOne.appendingPathComponent("01 One.wav"))
        try writeSong(albumOne.appendingPathComponent("02 Two.wav"))
        try writeSong(albumTwo.appendingPathComponent("01 Three.wav"))
        try writeSong(root.appendingPathComponent("Loose.wav"))
        try writeSong(hidden.appendingPathComponent("skip.wav"))            // hidden folders are skipped
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try cover.write(to: albumOne.appendingPathComponent("cover.png"))

        let scan = await SongLoader.scanLocal(from: root)

        #expect(scan.songs.count == 4)
        let byTitle = Dictionary(uniqueKeysWithValues: scan.songs.map { ($0.url.lastPathComponent, $0) })
        let one = try #require(byTitle["01 One.wav"]), three = try #require(byTitle["01 Three.wav"])
        let loose = try #require(byTitle["Loose.wav"])
        // Album One's cover is its own image; the others get the default cover.
        #expect(one.artwork == cover)
        #expect(byTitle["02 Two.wav"]?.artworkID == one.artworkID)
        #expect(three.artworkID != one.artworkID && three.artworkID != nil)
        #expect(loose.artworkID == SongLoader.defaultCoverArtworkID)
        // Untagged: Artist/Album folders give the artist; track numbers come from file names.
        #expect(one.artist == "ArtistA")
        #expect(three.artist == "ArtistB")
        #expect(one.trackNumber == 1 && byTitle["02 Two.wav"]?.trackNumber == 2)
        // Grouped per folder, so each subfolder becomes its own album.
        let groups = LibraryViewModel.groupedByFolder(scan.songs)
        #expect(groups.count == 3)
    }

    @Test func onlineLookupOnlyForIncompleteSongs() {
        let url = URL(fileURLWithPath: "/x.mp3")
        let complete = Song(title: "T", artist: "A", album: "Al", duration: 120, url: url)
        #expect(!MetadataEnricher.needsOnlineLookup(complete))
        #expect(MetadataEnricher.needsOnlineLookup(Song(title: "T", artist: "A", album: "No Album", duration: 120, url: url)))
        #expect(MetadataEnricher.needsOnlineLookup(Song(title: "T", artist: "Unknown Artist", album: "Al", duration: 120, url: url)))
        #expect(MetadataEnricher.needsOnlineLookup(Song(title: "T", artist: "A", album: "Al", duration: 0, url: url)))
    }

    // MARK: - Database

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DBTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func legacyJSONImportsOnceAndFollowsMovedFolder() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Old install: folder lived under an old app container path.
        let oldFolderKey = "/var/mobile/Containers/Data/Application/OLD/Documents/Music"
        let inFolder = Song(id: "s1", title: "One", artist: "A", album: "Al", duration: 60,
                            url: URL(fileURLWithPath: oldFolderKey + "/Album/01 One.mp3"))
        let elsewhere = Song(id: "s2", title: "Two", artist: "A", album: "Al", duration: 60,
                             url: URL(fileURLWithPath: "/somewhere/else/02 Two.mp3"))
        let libraryURL = dir.appendingPathComponent("Library.json")
        let playlistsURL = dir.appendingPathComponent("playlists.json")
        try JSONEncoder().encode([inFolder, elsewhere]).write(to: libraryURL)
        try JSONEncoder().encode([Playlist(id: "p1", name: "Mix", songIDs: ["s2", "s1"])]).write(to: playlistsURL)

        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        db.importLegacyJSONIfNeeded(libraryURL: libraryURL, playlistsURL: playlistsURL, bookmarkKeys: [oldFolderKey])

        // New install: the same folder now resolves to a different container.
        let newFolder = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/NEW/Documents/Music")
        db.setFolderLocations([oldFolderKey: newFolder])
        let songs = db.fetchSongs()

        #expect(songs.map(\.id) == ["s1", "s2"])
        #expect(songs[0].url.path == newFolder.path + "/Album/01 One.mp3")   // followed the move
        #expect(songs[1].url.path == "/somewhere/else/02 Two.mp3")           // no folder → absolute path kept
        #expect(db.fetchPlaylists().first?.songIDs == ["s2", "s1"])          // order kept

        // Old files kept as backups, and a second run doesn't import again.
        #expect(FileManager.default.fileExists(atPath: libraryURL.path + ".migrated"))
        try JSONEncoder().encode([elsewhere]).write(to: libraryURL)
        db.importLegacyJSONIfNeeded(libraryURL: libraryURL, playlistsURL: playlistsURL, bookmarkKeys: [])
        #expect(db.fetchSongs().count == 2)
    }

    @Test func saveSongsWritesOnlyWhatChanged() throws {
        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        let folder = URL(fileURLWithPath: "/music")
        db.saveFolder(key: "/music", url: folder)

        var a = Song(id: "a", title: "A", artist: "X", album: "Al", duration: 1, url: folder.appendingPathComponent("a.mp3"))
        let b = Song(id: "b", title: "B", artist: "X", album: "Al", duration: 1, url: folder.appendingPathComponent("b.mp3"))
        db.saveSongs([a, b])

        a.title = "A (renamed)"
        db.saveSongs([a])
        db.deleteSongs(ids: ["b"])
        db.waitForPendingWrites()

        let songs = db.fetchSongs()
        #expect(songs.map(\.title) == ["A (renamed)"])
        #expect(songs.first?.url.path == "/music/a.mp3")
    }

    @Test func databaseSortsAndSearchesSongs() throws {
        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        let folder = URL(fileURLWithPath: "/music")
        db.saveFolder(key: "/music", url: folder)
        func song(_ id: String, _ title: String, _ artist: String, _ album: String = "Al") -> Song {
            Song(id: id, title: title, artist: artist, album: album, duration: 1, url: folder.appendingPathComponent("\(id).mp3"))
        }
        db.saveSongs([
            song("1", "The Zebra", "Beyoncé"),
            song("2", "Track 10", "ABBA"),
            song("3", "Track 2", "ABBA"),
            song("4", "01 - apple", "Coldplay", "Café Hits"),
        ])
        // No waitForPendingWrites: queries must see writes queued before them.

        #expect(db.songIDs(sortedBy: .recent) == ["4", "3", "2", "1"])
        // Track numbers and "The" are ignored, numbers compare naturally (2 before 10).
        #expect(db.songIDs(sortedBy: .title) == ["4", "3", "2", "1"])
        #expect(SongSortKey.sortKey("01 - Apple") == "apple")
        #expect(SongSortKey.sortKey("07_Intro") == "intro")
        #expect(SongSortKey.sortKey("The Zebra") == "zebra")
        #expect(db.songIDs(sortedBy: .artist) == ["3", "2", "1", "4"])

        // Case and accents don't matter; every word must match somewhere; album counts.
        #expect(db.searchSongIDs("beyonce") == ["1"])
        #expect(db.searchSongIDs("CAFE") == ["4"])
        #expect(db.searchSongIDs("abba 10") == ["2"])
        #expect(db.searchSongIDs("track") == ["3", "2"])
        #expect(db.searchSongIDs("100%").isEmpty)  // % is literal, not a wildcard

        // Renaming updates the sort key.
        db.saveSongs([song("1", "Aardvark", "Beyoncé")])
        #expect(db.songIDs(sortedBy: .title) == ["1", "4", "3", "2"])
    }

    @Test(arguments: [
        // (title, artist, track) → expected
        ("04 21 Savage - Bad Guy (Chopped Not Slopped)", "21 Savage", 4, "Bad Guy (Chopped Not Slopped)"),
        ("21 Savage - Close My Eyes", "21 Savage", 3, "Close My Eyes"),
        ("01 - Intro", "Drake", 1, "Intro"),
        ("1. Intro", "Drake", 0, "Intro"),
        ("07_Intro", "Drake", 7, "Intro"),
        ("03 Bonnie & Clyde", "Jay-Z", 3, "Bonnie & Clyde"),
        ("Metallica – One", "Metallica", 0, "One"),
        ("Drake - Jumpman", "Drake & Future", 0, "Jumpman"),
        ("02 Beyonce - Halo", "Beyoncé", 2, "Halo"),
        ("Tyler the Creator -- Goblin", "Tyler, The Creator", 1, "Goblin"),
        ("Tyler The Creator- Transylvania", "Tyler, The Creator", 5, "Transylvania"),
        // Real titles that start with numbers or look like prefixes stay as they are.
        ("7 Rings", "Ariana Grande", 7, "7 Rings"),
        ("99 Problems", "Jay-Z", 99, "99 Problems"),
        ("21 Questions", "50 Cent", 0, "21 Questions"),
        ("1-800-273-8255", "Logic", 0, "1-800-273-8255"),
        ("Bad Guy", "Unknown Artist", 0, "Bad Guy"),
        ("Drake", "Drake", 0, "Drake"),
        ("Other Artist - Song", "Drake", 0, "Other Artist - Song"),
        ("Drakeo - Song", "Drake", 0, "Drakeo - Song"),
    ])
    func titleCleanup(_ c: (String, String, Int, String)) {
        #expect(SongTitle.cleaned(c.0, artist: c.1, trackNumber: c.2) == c.3)
    }

    @Test func coverThumbnailsAreSmallAndCached() async throws {
        // A 1200×1200 "cover"
        let big = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200),
                                          format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .image { ctx in UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200)) }
        let id = ArtworkStore.shared.save(try #require(big.jpegData(compressionQuality: 0.9)))

        // Many rows asking at once share one result.
        async let a = ArtworkThumbnails.shared.thumbnail(for: id)
        async let b = ArtworkThumbnails.shared.thumbnail(for: id)
        let (thumbA, thumbB) = await (a, b)

        let thumb = try #require(thumbA)
        #expect(thumb === thumbB)
        #expect(max(thumb.size.width, thumb.size.height) <= 420)
        #expect(ArtworkThumbnails.shared.cached(id) === thumb)  // instant next time
    }

    @Test func identicalArtworkIsStoredOnce() {
        let art = Data("same cover".utf8)
        let a = Song(title: "1", artist: "", album: "", duration: 0, url: URL(fileURLWithPath: "/a.mp3"), artwork: art)
        let b = Song(title: "2", artist: "", album: "", duration: 0, url: URL(fileURLWithPath: "/b.mp3"), artwork: art)
        #expect(a.artworkID == b.artworkID)
    }

    // MARK: - Album details

    private func albumSong(_ id: String, _ title: String, artist: String, album: String = "Goblin",
                           year: String = "", genre: String = "", track: Int = 0, art: String? = "real") -> Song {
        Song(id: id, title: title, artist: artist, album: album, duration: 1,
             url: URL(fileURLWithPath: "/music/\(id).mp3"), artworkID: art,
             genre: genre, year: year, trackNumber: track)
    }

    @Test func albumLookupPicksTheRightRelease() throws {
        let json = """
        {"releases": [
          {"id": "bootleg", "score": 100, "title": "Goblin", "status": "Bootleg", "date": "2010", "track-count": 18,
           "artist-credit": [{"name": "Tyler, The Creator"}], "release-group": {"primary-type": "Album"}},
          {"id": "short", "score": 100, "title": "Goblin", "status": "Official", "date": "2011-05-10", "track-count": 15,
           "artist-credit": [{"name": "Tyler, The Creator"}], "release-group": {"primary-type": "Album"}},
          {"id": "deluxe", "score": 100, "title": "Goblin (Deluxe Edition)", "status": "Official", "date": "2011-05-10",
           "track-count": 18, "artist-credit": [{"name": "Tyler, The Creator"}], "release-group": {"primary-type": "Album"}},
          {"id": "other-artist", "score": 95, "title": "Goblin", "status": "Official", "date": "2001", "track-count": 18,
           "artist-credit": [{"name": "Someone Else"}], "release-group": {"primary-type": "Album"}},
          {"id": "low-score", "score": 40, "title": "Goblin", "status": "Official", "track-count": 18,
           "artist-credit": [{"name": "Tyler, The Creator"}]}
        ]}
        """
        let hits = try #require(try JSONDecoder().decode(MBReleaseSearch.self, from: Data(json.utf8)).releases)

        // 18 songs: an official 18-track release (title ignoring "(Deluxe Edition)") beats the 15-track one and the bootleg.
        #expect(AlbumLookup.bestRelease(hits, album: "Goblin", artist: "Tyler The Creator", songCount: 18)?.id == "deluxe")
        // 15 songs: the closest track count wins.
        #expect(AlbumLookup.bestRelease(hits, album: "Goblin", artist: "Tyler, The Creator", songCount: 15)?.id == "short")
        // Wrong artist or wrong title: nothing.
        #expect(AlbumLookup.bestRelease(hits, album: "Goblin", artist: "Drake", songCount: 18) == nil)
        #expect(AlbumLookup.bestRelease(hits, album: "Wolf", artist: "Tyler, The Creator", songCount: 18) == nil)

        #expect(AlbumLookup.sameTitle("I Don’t Like Shit, I Don’t Go Outside: An Album by Earl Sweatshirt",
                                      "I Don't Like Shit, I Don't Go Outside"))
        #expect(AlbumLookup.sameTitle("To Pimp a Butterfly", "To Pimp A Butterfly"))
        #expect(!AlbumLookup.sameTitle("Graduation", "Late Registration"))
    }

    @Test func albumDetailsOnlyFillGaps() {
        let info = AlbumInfo(key: "goblin|tyler, the creator", releaseID: "rel", releaseGroupID: "rg",
                             title: "Goblin", artist: "Tyler, The Creator", year: "2011", genre: "Hip Hop",
                             tracks: [.init(disc: 2, number: 11, title: "Analog", artist: "Tyler, The Creator feat. Hodgy Beats"),
                                      .init(disc: 1, number: 4, title: "She", artist: "Tyler, The Creator feat. Frank Ocean")],
                             hasCover: true)
        func apply(_ s: Song, cover: String? = "cover") -> Song {
            AlbumLookup.apply(info, to: s, album: "Goblin", coverID: cover, defaultArtworkID: "default")
        }

        // Gaps get filled; the "album name as artist" tag gets the track's real artist.
        let analog = apply(albumSong("a", "Analog", artist: "Goblin", art: "default"))
        #expect(analog.year == "2011")
        #expect(analog.genre == "Hip Hop")
        #expect(analog.trackNumber == 11)
        #expect(analog.artist == "Tyler, The Creator feat. Hodgy Beats")
        #expect(analog.artworkID == "cover")
        #expect(analog.musicBrainzReleaseID == "rel")
        #expect(analog.discNumber == 0)   // discs are left to the files

        // Real values are kept; "(feat. …)" in our title still matches the track.
        let she = apply(albumSong("s", "She (feat. Frank Ocean)", artist: "Tyler, The Creator",
                                  year: "2012", genre: "Rap", track: 0, art: "real"))
        #expect(she.year == "2012")
        #expect(she.genre == "Rap")
        #expect(she.artist == "Tyler, The Creator")
        #expect(she.artworkID == "real")
        #expect(she.trackNumber == 4)

        // Self-titled albums keep their artist.
        let metallica = AlbumInfo(key: "m", releaseID: "r", artist: "Metallica",
                                  tracks: [.init(disc: 1, number: 1, title: "Enter Sandman", artist: "Metallica")])
        let sandman = AlbumLookup.apply(metallica, to: albumSong("m", "Enter Sandman", artist: "Metallica", album: "Metallica"),
                                        album: "Metallica", coverID: nil, defaultArtworkID: nil)
        #expect(sandman.artist == "Metallica")
    }

    @Test func albumGroupsSkipCompleteAlbums() {
        let songs = [
            albumSong("1", "Yonkers", artist: "Tyler, The Creator", track: 2),
            albumSong("2", "Analog", artist: "Goblin", track: 11),
            albumSong("3", "Done", artist: "X", album: "Complete", year: "2020", genre: "Pop", track: 1),
            albumSong("4", "Loose", artist: "Y", album: "No Album"),
        ]
        let groups = AlbumLookup.groups(in: songs, defaultArtworkID: "default")
        #expect(groups.map(\.album) == ["Goblin"])
        #expect(groups.first?.artist == "Tyler, The Creator")   // not "Goblin"
        #expect(groups.first?.needsCover == false)
    }

    @Test func albumInfoIsSavedInDatabase() throws {
        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        let info = AlbumInfo(key: "k", releaseID: "r", year: "2011",
                             tracks: [.init(disc: 1, number: 1, title: "T", artist: "A")], hasCover: true)
        db.saveAlbumInfo(info)
        db.saveAlbumInfo(AlbumInfo(key: "missing"))
        let saved = try #require(db.albumInfo(key: "k"))
        #expect(saved.tracks == info.tracks)
        #expect(saved.year == "2011")
        #expect(db.albumInfo(key: "missing")?.found == false)
        #expect(db.albumInfo(key: "nope") == nil)
    }

    // MARK: - Nothing is written into users' folders

    @Test func legacySidecarCleanupOnlyRemovesOurFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sidecars-\(UUID().uuidString)")
        let album = root.appendingPathComponent("Album")
        let meta = album.appendingPathComponent(".metadata")
        try fm.createDirectory(at: meta, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let song = album.appendingPathComponent("01 Song.mp3")
        try Data("audio".utf8).write(to: song)
        let cover = album.appendingPathComponent("01 Song.jpg")              // the user's own image
        try Data("jpg".utf8).write(to: cover)
        let ours = meta.appendingPathComponent("01 Song.json")
        try JSONSerialization.data(withJSONObject: ["source": "local", "confidence": 1.0, "title": "Song",
                                                    "artist": "A", "album": "Album", "musicBrainzReleaseID": ""])
            .write(to: ours)
        let theirs = meta.appendingPathComponent("notes.json")                 // some other app's file
        try Data(#"{"hello":"world"}"#.utf8).write(to: theirs)

        LegacySidecars.remove(for: song)
        #expect(!fm.fileExists(atPath: ours.path))
        #expect(fm.fileExists(atPath: theirs.path))      // not ours: kept
        #expect(fm.fileExists(atPath: cover.path))       // images are never touched
        #expect(fm.fileExists(atPath: song.path))
        #expect(fm.fileExists(atPath: meta.path))        // still holds another file

        // Folder-wide cleanup removes ours and the folder once it's empty.
        try JSONSerialization.data(withJSONObject: ["source": "x", "confidence": 0.6, "title": "T",
                                                    "artist": "A", "album": "B", "musicBrainzReleaseID": "id"])
            .write(to: meta.appendingPathComponent("02 Other.json"))
        try fm.removeItem(at: theirs)
        #expect(LegacySidecars.cleanUp(in: root) == 1)
        #expect(!fm.fileExists(atPath: meta.path))
        #expect(fm.fileExists(atPath: cover.path))
    }

    @Test func enrichingASongWritesNothingIntoItsFolder() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("nowrite-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Artist - Title.mp3")
        try Data("not really audio".utf8).write(to: file)

        // Complete tags: takes the offline early exit (which used to write a sidecar).
        let song = Song(title: "Title", artist: "Artist", album: "Album", duration: 120, url: file)
        _ = try await MetadataEnricher.enrich(song)
        #expect(try fm.contentsOfDirectory(atPath: folder.path) == ["Artist - Title.mp3"])
    }

    // MARK: - Songs imported on their own

    @Test func singleFileSongFollowsItsBookmark() throws {
        let db = try LibraryDatabase(dbQueue: DatabaseQueue())
        let file = URL(fileURLWithPath: "/Downloads/Loose Song.mp3")
        db.saveFolder(key: "/Downloads/Loose Song.mp3", url: file)   // the file is its own source
        db.saveSongs([Song(id: "loose", title: "Loose Song", artist: "A", album: "B", duration: 1, url: file)])
        db.waitForPendingWrites()
        #expect(db.fetchSongs().first?.url.path == "/Downloads/Loose Song.mp3")

        // After iOS moves things, the song follows the file's resolved bookmark.
        db.setFolderLocations(["/Downloads/Loose Song.mp3": URL(fileURLWithPath: "/New/Place/Loose Song.mp3")])
        #expect(db.fetchSongs().first?.url.path == "/New/Place/Loose Song.mp3")
    }

    @Test func songFilesAreToldApartFromFolders() {
        #expect(LibraryViewModel.isSongFile(URL(fileURLWithPath: "/a/Song.FLAC")))
        #expect(LibraryViewModel.isSongFile(URL(fileURLWithPath: "/a/b/Track 01.mp3")))
        #expect(!LibraryViewModel.isSongFile(URL(fileURLWithPath: "/a/Album", isDirectory: true)))
        #expect(!LibraryViewModel.isSongFile(URL(fileURLWithPath: "/a/cover.jpg")))
    }
}
