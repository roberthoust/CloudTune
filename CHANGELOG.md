# Changelog

All notable changes to CloudTune. Versions follow the App Store releases.

## 1.0.0 (unreleased)

First App Store release.

### Library
- Add music folders from the Files app (On My iPhone, iCloud Drive, connected drives), including all their subfolders, or pick single songs. Nothing is copied.
- Each folder of songs becomes an album with its own cover image.
- Titles cleaned up automatically; missing artists, albums, years, track numbers and covers filled in from tags, folder names, MusicBrainz and the Cover Art Archive.
- Songs, Albums, Folders and Search, with sorting; a local SQLite database keeps large libraries fast.
- Remove songs, albums or folders from the long-press menu or the Sources screen; removed songs can be restored.
- Warning when a folder can't be reached any more, with a way to pick it again.

### Playback
- Background playback, lock screen and Control Center controls, headphone and interruption handling.
- 5-band equalizer with presets; speed and pitch control.
- Queue, shuffle and repeat; a sample song to try the player before adding music.

### Playlists
- Create, edit and reorder playlists, with custom covers.

### Dropbox
- Connect Dropbox (read-only) and add folders.
- Songs stream in about a second (MP3, FLAC, WAV, AIFF), with a loading indicator; M4A downloads first.
- Download songs for offline listening, and remove downloads to free space.
- Tags and covers read without downloading whole files.

### CloudTune Pro
- One-time purchase ($9.99): equalizer, speed & pitch on every song, and Dropbox.
- Without Pro, speed & pitch works on 3 songs a day.

### Privacy
- No accounts, analytics, ads or tracking. Privacy policy and support pages on GitHub Pages.
