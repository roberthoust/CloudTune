import Foundation

/// Where versions before the database kept the library and playlists as JSON.
/// Only used by `LibraryDatabase.importLegacyJSONIfNeeded` to move them into the database once.
enum FilePersistence {
    private static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first! }
    static var libraryURL: URL { docs.appendingPathComponent("Library.json") }
    static var playlistsURL: URL { docs.appendingPathComponent("playlists.json") }
}
