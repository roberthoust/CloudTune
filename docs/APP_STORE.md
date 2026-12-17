# App Store listing (draft)

Everything to paste into App Store Connect for version 1.0. Lengths are checked against Apple's limits. Items marked **TO DECIDE** need the owner.

## App information

| Field | Value |
| --- | --- |
| Name (30 max) | **CloudTune** (TO DECIDE: confirm after the trademark search) |
| Subtitle (30 max) | **Play the music you own** (22). Alternatives: "MP3 & FLAC player for Files" (27), "Your music files, beautifully" (29) |
| Bundle ID | `com.robb.CloudTune` |
| SKU | `cloudtune-ios` |
| Primary category | Music |
| Secondary category | (none) |
| Price | Free, with one in-app purchase |
| Availability | All countries |
| Devices | iPhone only, iOS 17 or later |
| Copyright | 2026 Robert Houst |
| Support URL | https://roberthoust.github.io/CloudTune/support/ |
| Privacy Policy URL | https://roberthoust.github.io/CloudTune/privacy/ |
| Marketing URL | (optional) https://roberthoust.github.io/CloudTune/ |
| Support email (review contact) | TO DECIDE: the dedicated support address |

## Promotional text (170 max, can change any time without review)

> Your own MP3 and FLAC files, tidied into a real library. Stream from Dropbox, slow songs down or speed them up, and shape the sound with the equalizer.

(151 characters)

## Description (4000 max)

> CloudTune is a music player for the music you own.
>
> Point it at a folder in the Files app, on your iPhone, in iCloud Drive or on a connected drive, and CloudTune turns your MP3, FLAC, M4A, WAV and AIFF files into a tidy library. Nothing is copied and nothing is uploaded: your music stays where it is.
>
> A LIBRARY THAT TIDIES ITSELF
> • Add a single album or a whole music folder with all its album folders.
> • Messy titles are cleaned up automatically.
> • Missing artists, albums, years, track numbers and covers are filled in for you.
> • Browse by songs, albums and folders, and search everything instantly, even with thousands of songs.
>
> PLAY IT YOUR WAY
> • Playlists with your own covers, easy to reorder.
> • Background playback, lock screen and Control Center controls.
> • Pauses when headphones are unplugged, and picks up after calls.
>
> MAKE IT SOUND RIGHT (CloudTune Pro)
> • A 5-band equalizer with presets.
> • Speed and pitch control: slowed, sped up, or anything in between. Try it free on 3 songs a day.
>
> YOUR DROPBOX, TOO (CloudTune Pro)
> • Connect Dropbox with read-only access and add your music folders.
> • Songs start playing in about a second while they stream.
> • Download songs for offline listening, and remove downloads to free space.
>
> ONE PURCHASE, NO SUBSCRIPTION
> CloudTune Pro is a one-time purchase that unlocks the equalizer, speed & pitch on every song, and Dropbox. Everything else is free.
>
> PRIVATE BY DESIGN
> No account, no ads, no analytics, no tracking. Your library stays on your iPhone. To fill in missing song details, CloudTune looks them up in the free MusicBrainz and Cover Art Archive databases.
>
> CloudTune plays music files you already have. It doesn't include a music catalog or a streaming subscription.

## Keywords (100 max, comma-separated, no spaces needed)

```
mp3 player,flac,offline,music library,equalizer,slowed,nightcore,pitch,speed,dropbox,files,folder
```

(97 characters. The app name and category are indexed already, so "CloudTune" and "music" alone aren't repeated.)

## What's New (version 1.0)

> First release.

## In-app purchase

| Field | Value |
| --- | --- |
| Type | Non-consumable |
| Reference name | CloudTune Pro |
| Product ID | `com.robb.CloudTune.pro` |
| Price | $9.99 (tier matching USD 9.99) |
| Display name (35 max) | CloudTune Pro |
| Description (45 max) | EQ, speed & pitch, and Dropbox. Pay once. (41) |
| Family Sharing | On |
| Review screenshot | the CloudTune Pro screen (`screenshots/review-paywall.png`) |
| Review notes | "Unlocks the equalizer, speed & pitch for every song and Dropbox. Open the player and tap the EQ button, or Settings → CloudTune Pro." |

The purchase is submitted together with the first app version.

## Age rating

Answer **None / No** to every content question (violence, sexual content, profanity, drugs, gambling, horror, medical, etc.).

- Unrestricted web access: **No** (the only web page is Dropbox's sign-in, in a system sign-in sheet)
- User-generated content, messaging, chat: **No**
- Advertising: **No**
- Parental controls / age assurance: **No**

Expected rating: **4+**.

## App Privacy ("nutrition label")

- Does the app collect data? **No, Data Not Collected.**

Why this is correct: nothing is sent to the developer, and there are no analytics, crash-reporting or ad SDKs. Song details sent to MusicBrainz and the Cover Art Archive are lookups answered by independent public databases and not kept by the developer or partners on the developer's behalf. Dropbox sign-in happens on Dropbox's page; tokens stay in the device Keychain and files come from the user's own account. Purchases are handled by Apple.

Privacy manifest (`PrivacyInfo.xcprivacy`): no tracking, no collected data types; required-reason APIs declared (UserDefaults CA92.1, system boot time 35F9.1).

## Export compliance

- Uses encryption? Only standard HTTPS through Apple's APIs, which is exempt. `ITSAppUsesNonExemptEncryption = NO` is set in the app, so App Store Connect won't ask on each build.

## Notes for App Review

> CloudTune plays music files the user already owns. It doesn't include music.
>
> To try it without adding files: on the first screen, tap "Try a Sample Song". The sample is "Study and Relax" by Kevin MacLeod, released into the public domain (CC0 1.0, via FreePD).
>
> To try your own files: tap "Add a Music Folder" and pick any folder with MP3, M4A, FLAC or WAV files (On My iPhone or iCloud Drive).
>
> CloudTune Pro (one-time, non-consumable) unlocks the equalizer, speed & pitch for every song, and Dropbox. Without Pro, speed & pitch works on 3 songs a day. Open the player and tap the equalizer button to see the purchase screen; Restore Purchases is on that screen and in Settings.
>
> Dropbox (Pro) is optional and uses read-only access: Settings → Connect Dropbox (after buying Pro in the sandbox), then sign in with any Dropbox account. No demo account is needed for the rest of the app.
>
> Song details are looked up in the public MusicBrainz database; no personal data is collected.

Sign-in required for review: **No.**

## Screenshots

iPhone 6.9" (1320 × 2868, iPhone 16 Pro Max simulator, clean 9:41 status bar), in `docs/screenshots/`. Only the free sample song re-tagged with made-up artists and albums, and generated abstract covers: no real music or album art. Upload in this order:

1. `01-player.png`: now playing
2. `02-albums.png`: albums grid
3. `03-album.png`: an album, with the mini player
4. `04-speed-pitch.png`: speed & pitch (slowed to 0.85×)
5. `05-welcome.png`: first launch

`review-paywall.png` is for the in-app purchase review only. Apple scales 6.9" screenshots down for smaller iPhones, so one set is enough.

Optional later: captions on a colored background ("Your music, tidied up", "Slow it down"…) make App Store screenshots stand out; plain screenshots are accepted.
