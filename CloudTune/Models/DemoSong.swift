//
//  DemoSong.swift
//  CloudTune
//
//  A short bundled track so anyone (including App Review) can try the player before importing music.
//  It's never added to the library.
//
//  "Study and Relax" by Kevin MacLeod, CC0 1.0 (public domain dedication) via FreePD.
//  Trimmed to 90 seconds with a fade-out.
//

import Foundation

enum DemoSong {
    static let id = "cloudtune.demo-song"

    static var song: Song? {
        guard let url = Bundle.main.url(forResource: "DemoSong", withExtension: "m4a") else { return nil }
        return Song(id: id, title: "Study and Relax", artist: "Kevin MacLeod",
                    album: "CloudTune Sample", duration: 90, url: url,
                    artworkID: SongLoader.defaultCoverArtworkID, genre: "Chill")
    }
}
