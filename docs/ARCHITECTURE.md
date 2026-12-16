# CloudTune architecture

CloudTune is a single-target SwiftUI app (iPhone, iOS 17+). State lives in a few `ObservableObject` view models created in `CloudTuneApp` and passed down as environment objects. Persistence is a local SQLite database; there is no server.

```
CloudTuneApp
├── LibraryViewModel      songs, folders, albums, import, lookups, removal
├── PlaybackViewModel     queue, play/pause/seek, now playing, lock screen
├── PlaylistViewModel     playlists and their covers
├── ImportState           "Importing…" overlay
└── ProStore              StoreKit 2 purchase, free speed & pitch allowance
```

## Folders

| Folder | What's in it |
| --- | --- |
| `AudioEngine/` | `AudioEngine` (the AVAudioEngine graph, streaming player, audio session, interruptions, route changes) and `EQManager` (bands, presets) |
| `Cloud/` | Dropbox: `DropboxAuth` (PKCE sign-in, token refresh, Keychain), `DropboxClient` (API calls, range downloads, temporary links), `DropboxAccount` (UI state), `CloudDownloads` (downloads, prefetch, stream links, tag reading over HTTP) |
| `Managers/` | `SongLoader` (scanning), `ArtworkStore` and `ArtworkThumbnails` (covers), `BookmarkStore` and `SecurityScopeKeeper` (folder access), `ProStore`, `Keychain`, `PlaylistCovers` |
| `Models/` | `Song`, `Playlist`, `CloudFile`, `HiddenSong`, title cleanup |
| `Storage/` | `LibraryDatabase` (GRDB schema, migrations, queries), `AlbumMappingStore` |
| `ViewModels/` | the view models above |
| `Views/` | SwiftUI screens by area: Library, Player, Playlist, Search, EQ, Pro, Cloud, Metadata (online lookups), Shared |

## Import pipeline

1. The user picks a folder (`fileImporter`). A security-scoped bookmark is saved so the folder can be reopened after relaunch; `SecurityScopeKeeper` keeps access open while the app runs.
2. `SongLoader.scanLocal` lists the folder and its subfolders (hidden folders and packages skipped, 8 levels deep) and reads each file's tags with `AVURLAsset.load(...)`, four files at a time. A cover image in each folder (`cover.jpg`, `folder.png`…) is the fallback artwork for that folder's songs.
3. `MetadataEnricher.enrichLocal` fills gaps without the network: album artist, folder names (`Artist/Album/song`, or `Artist - Album`), file names (`01 - Title`). Titles are cleaned (`SongTitle.cleaned`: track numbers, "(Official Audio)", underscores…).
4. Each folder that directly holds songs becomes an album; its name is the most common album tag, else the folder name (`resolveFinalAlbumName`).
5. Songs are saved and shown immediately.
6. In the background, songs still missing details are looked up one per second on MusicBrainz (its rate limit), then albums missing a year, genre, cover or track numbers are looked up per album (`AlbumLookup`). Results update songs in place.

Removing a song from a folder hides it (table `hiddenSong`) so a rescan doesn't bring it back; adding the folder again restores it. Nothing is ever deleted from the user's files.

## Database

GRDB over one SQLite file in Application Support. Every schema change is a new migration; old ones are never edited.

| Migration | Change |
| --- | --- |
| `v1` | songs, folders, playlists, playlist songs (the old JSON library is imported once on first launch) |
| `v2-sort-search` | sort keys and indexes for title, artist, album; search |
| `v3-clean-titles`, `v4-clean-titles-punctuation` | clean stored titles |
| `v5-album-info` | album details from the per-album lookup |
| `v6-hidden-songs` | songs removed from a folder, so they can be restored |

Songs store a folder key and a path relative to that folder (or a Dropbox path for cloud songs). Full URLs are rebuilt from the folders' current locations at launch, so an app update that moves the container doesn't force a rescan.

Cover art is stored outside the database in `ArtworkStore`, keyed by a SHA-256 of the image, so an album's songs share one file. `ArtworkThumbnails` makes downsized (420 px) thumbnails with ImageIO, caches up to 64 MB in memory and keeps them on disk.

## Playback

```
local file:   AVAudioPlayerNode → AVAudioUnitEQ (5 bands) → AVAudioUnitTimePitch → mainMixer → output
Dropbox:      AudioStreaming player → its own EQ → its own TimePitch → output
```

- `AudioEngine` is the only owner of the audio session. It handles interruptions (calls, Siri) and route changes (pause when headphones are unplugged).
- Streaming uses [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) with a Dropbox temporary link (valid 4 hours, reused for 3). The EQ and speed/pitch values are copied onto the streaming player's units, so they sound the same. MP3, FLAC, WAV and AIFF stream; M4A downloads first. If a stream fails, the song downloads and plays instead.
- `PlaybackViewModel` owns the queue, shuffle and repeat, the now-playing info and the remote commands, and downloads the next Dropbox song ahead of time.

## Dropbox

- Sign-in: OAuth 2 authorization code with PKCE in `ASWebAuthenticationSession`. Only the public app key is in the app; there is no app secret. Access and refresh tokens are kept in the Keychain and refreshed shortly before they expire (also when the app comes to the foreground).
- Scopes are read-only: list folders and read files.
- Tags are read without downloading whole files: the first 256 KB, then the full ID3 tag for MP3, or the `moov` box (from the start, or the end of the file) for M4A.
- Downloads go to Application Support, excluded from iCloud backup, and can be removed per song, per folder or all at once.

## CloudTune Pro

`ProStore` loads the product (`com.robb.CloudTune.pro`), buys and restores with StoreKit 2, and listens for transaction updates; only verified, unrevoked transactions count. Free users get speed & pitch on 3 songs a day; that count lives in the Keychain so deleting the app doesn't reset it. The local `CloudTune.storekit` file lets purchases be tested without App Store Connect.

## Tests

- `CloudTuneTests` (Swift Testing): import and scanning, the database and migrations, title cleanup, album naming, hidden songs, Dropbox sign-in and API calls with a mocked `URLProtocol`, tag reading over HTTP ranges, the Pro allowance. Streaming tests run only when a local test server is up.
- `CloudTuneUITests`: the first-run path (welcome, sample song, player, Pro screen).
- CI (`.github/workflows/ci.yml`) runs both on macOS for every push to `main` and every pull request.
