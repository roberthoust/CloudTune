# CloudTune

[![CI](https://github.com/roberthoust/CloudTune/actions/workflows/ci.yml/badge.svg)](https://github.com/roberthoust/CloudTune/actions/workflows/ci.yml)

An iPhone music player for the music you own. Point it at a folder in the Files app, or at a Dropbox folder, and it builds a tidy library from your MP3, FLAC, M4A, WAV and AIFF files, without copying them.

Built with Swift, SwiftUI, AVAudioEngine, SQLite (GRDB) and StoreKit 2. No accounts, no tracking, no server.

<p>
<img src="docs/screenshots/01-player.png" width="200" alt="Now playing">
<img src="docs/screenshots/02-albums.png" width="200" alt="Albums">
<img src="docs/screenshots/03-album.png" width="200" alt="An album">
<img src="docs/screenshots/04-speed-pitch.png" width="200" alt="Speed and pitch">
</p>

<sub>Screenshots use made-up artists and generated covers.</sub>

## Features

- **Your files, where they are:** add a folder (with all its album subfolders) from On My iPhone, iCloud Drive or a connected drive, or pick single songs. Nothing is copied; access is kept with security-scoped bookmarks.
- **A library that tidies itself:** titles are cleaned up, and missing artists, albums, years, track numbers and covers are filled in from the file tags, the folder names and then MusicBrainz and the Cover Art Archive, in the background.
- **Fast with big libraries:** songs, albums, folders and search come from a local SQLite database; a 1,000-song library is ready about half a second after launch.
- **Playlists** with custom covers and drag-to-reorder.
- **Equalizer** (5 bands, presets) and **speed & pitch** (slowed, sped up, or anything in between).
- **Dropbox:** read-only sign-in, then songs start streaming in about a second; download them for offline listening.
- Background playback, lock screen and Control Center controls, AirPods and headphone handling, interruptions.
- **CloudTune Pro**, a one-time purchase: equalizer, speed & pitch on every song (free: 3 songs a day) and Dropbox.

## How it works

| Area | Approach |
| --- | --- |
| Import | `SongLoader` walks the folder, reads tags with the async AVFoundation APIs four files at a time, and shows songs right away. Online lookups run afterwards, one per second (MusicBrainz's limit), and update songs in place. |
| Storage | GRDB (SQLite) with versioned migrations. Songs store a folder key plus a relative path, so a moved app container doesn't force a rescan. Cover art lives in a content-addressed `ArtworkStore`, with downsized thumbnails cached in memory and on disk. |
| Playback | One `AVAudioEngine` graph: player → 5-band `AVAudioUnitEQ` → `AVAudioUnitTimePitch` → output. Dropbox songs stream through [AudioStreaming](https://github.com/dimitris-c/AudioStreaming), with the same EQ and speed/pitch settings applied to its nodes. |
| Dropbox | OAuth 2 with PKCE in `ASWebAuthenticationSession` (no SDK, no app secret), tokens in the Keychain. Tags are read with HTTP range requests (ID3 header, or the MP4 `moov` box) instead of downloading whole files. |
| Purchases | StoreKit 2 with transaction verification. The free speed & pitch allowance is kept in the Keychain so reinstalling doesn't reset it. |

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Build and run

Requirements: Xcode 16 or later, iOS 17 or later (iPhone).

```bash
git clone https://github.com/roberthoust/CloudTune.git
open CloudTune/CloudTune.xcodeproj
```

Pick an iPhone simulator or your iPhone and press Run. Swift packages (GRDB, AudioStreaming) are fetched automatically.

**Purchases without an App Store account:** the shared `CloudTune` scheme uses the local `CloudTune.storekit` configuration, so "Unlock Pro" works in the simulator and in debug builds. Manage test transactions in Xcode under Debug → StoreKit → Manage Transactions.

**Tests:**

```bash
xcodebuild test -project CloudTune.xcodeproj -scheme CloudTune \
  -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:CloudTuneTests
```

Unit tests cover import, the database and its migrations, title cleanup, Dropbox sign-in and tag reading (with a mocked network), and the Pro allowance. A UI test walks the first-run path: welcome screen, sample song, player, Pro screen. CI runs both on every push and pull request.

## Privacy

CloudTune collects no personal data. The library stays on the device; song and album lookups send only the song details to MusicBrainz and the Cover Art Archive. See the [privacy policy](https://roberthoust.github.io/CloudTune/privacy/).

## Status

Version 1.0 is feature complete and being prepared for the App Store. See [CHANGELOG.md](CHANGELOG.md).

## License

Copyright © 2026 Robert Houst. All rights reserved. The source is published for viewing and reference only; see [LICENSE](LICENSE).
