# CloudTune

An iOS music player for the music you own: MP3, FLAC, M4A, WAV and more, straight from your folders in the Files app.

Built with Swift, SwiftUI, AVAudioEngine, SQLite (GRDB) and StoreKit 2.

<!-- Add 2-3 screenshots here, for example:
<img src="screenshots/library.png" width="250"> <img src="screenshots/player.png" width="250">
-->

## Features

- Import whole folders; titles, albums, years and covers are filled in automatically (MusicBrainz)
- Fast library: songs, albums, folders and search, stored in a local SQLite database
- Playlists with drag-to-reorder and custom covers
- Equalizer, and speed & pitch control (slowed, sped up, anything in between)
- Background playback, lock screen controls, headphone handling
- CloudTune Pro: a one-time in-app purchase

## Tech

- Swift, SwiftUI
- AVAudioEngine (EQ and time/pitch effects)
- GRDB (SQLite) with migrations
- StoreKit 2

## Run it

1. Clone the repo
   ```
   git clone https://github.com/roberthoust/CloudTune.git
   ```
2. Open `CloudTune.xcodeproj` in Xcode
3. Pick a simulator or your iPhone and press Run

In-app purchases can be tested without an App Store account: the scheme uses the local `CloudTune.storekit` configuration.

## Status

In progress. Working on the final features before submitting to the App Store.
