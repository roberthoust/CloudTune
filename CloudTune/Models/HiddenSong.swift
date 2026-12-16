//
//  HiddenSong.swift
//  CloudTune
//
//  A song the user removed from the library while keeping its folder. It stays out of the
//  library when the folder is scanned again, and can be restored from Sources.
//

import Foundation

struct HiddenSong: Identifiable, Equatable {
    let song: Song
    /// The library folder it came from (nil when unknown).
    let folderKey: String?
    let hiddenAt: Date

    var id: String { song.id }
}
