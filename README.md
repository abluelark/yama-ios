# Yama for iOS

Yama for iOS is a native iPhone and CarPlay player for gonic and other Subsonic/OpenSubsonic-compatible servers.
It is the companion to the [Yama web player](https://github.com/abluelark/yama).
Built with SwiftUI, Swift 6 strict concurrency, AVFoundation, and the CarPlay framework.
There are no third-party dependencies.

## Features

- Browse albums (recently added, recently played, most played, random, A-Z), artists, and search.
- Library picker for servers with more than one music folder.
- Shuffle (restoring the original order when turned off), repeat off/all/one, and a queue with Play Next, Add to Queue, reordering, removing, and clearing.
- The queue and the position in the song are still there after iOS closes the app, paused.
- Playlists: play, shuffle, download, create, rename, and delete them, and add or remove songs.
  Removing is refused when a playlist lists files that are missing from the library, because the server's positions would then point at a different song.
- Favorites for songs, albums, and artists, stored on the server and shared with the web player.
- Multi-disc albums have Play, Shuffle, Play Next, and Add to Queue for each disc.
- Gapless playback: the next song is always preloaded in an `AVQueuePlayer`, so it starts the moment the current one ends.
- Loudness leveling (Off, Track, Album, Automatic), from ReplayGain tags when a song has them, otherwise from loudness Yama measures (EBU R128) when a song is downloaded or plays through once.
  The gain is applied inside each song's audio with peak protection, so it changes exactly at the boundary between gapless songs.
- Streaming quality on cellular (Original, 256, 192, or 128 kbps).
  The server converts songs to MP3 while they play; Wi-Fi, downloads, and radio always use the original files.
- Downloads of albums, discs, or songs, as the original files, in a background session that keeps going while Yama is closed.
  Downloaded songs and covers work offline from Downloads in the Library tab, and plays made offline are reported once the server is reachable.
- Background playback with lock screen, Control Center, and headphone controls, including shuffle and repeat.
- AirPlay 2 from the route picker in Now Playing or Control Center.
  Audio is sent as an audio stream, not handed to the receiver as a video, so it goes to speakers as music and the radio reception effects, which run on the iPhone, stay in the signal.
- Plays are reported to the server after half a track or four minutes of listening, like the web player.
- Live radio, compatible with the web player's (see below).
- CarPlay: Recent, Radio, Downloads, Played, Artists, and Top tabs (as many as the car allows), album track lists, Shuffle All, stations, and the system Now Playing screen with a reception button and the station list.

## Radio

Radio works the same as in the [web player](https://github.com/abluelark/yama#radio).
A gonic library whose name contains the word "radio" adds a Radio tab, and its stations are kept out of the music views.

- Every station is live.
  Its position comes from the clock and the same per-station offset as the web player, so the iPhone, CarPlay, and the browser all hear the same moment.
- A station's running order in its lyrics tag drives what is on air, its progress, and Up Next, in the app, on the lock screen, and in CarPlay.
- Pausing and resuming rejoins the station live, previous and next change station, and nothing is scrobbled.
- Reception (Hi-Fi, FM, AM, Shortwave) is remembered and defaults to FM.
  The effects mirror the web player's Web Audio graph (band limits, broadcast compression, saturation, fading, hiss, crackle, and a heterodyne whistle), processed in an `MTAudioProcessingTap` on the station's audio.
  Changing station plays a burst of tuning static.

## Requirements

- Xcode 27 or later, with the iOS Simulator runtime (`xcodebuild -downloadPlatform iOS`).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- iOS 26.1 or later on the device.

## Setup

The Xcode project is generated from `project.yml` and is not committed.
Run `xcodegen` after cloning and after adding, removing, or renaming files.

```sh
xcodegen
open Yama.xcodeproj
```

To run on a device, copy the signing template and set your team ID:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

`Config/Local.xcconfig` is gitignored.

## CarPlay

CarPlay audio apps need Apple's `com.apple.developer.carplay-audio` entitlement.
Only paid Apple Developer Program members can request it, at <https://developer.apple.com/contact/carplay/>.

Until it is granted, the entitlement is applied only to Simulator builds, where provisioning is not checked.
Xcode 27 can only show CarPlay for a connected iPhone running a build with the entitlement, so CarPlay cannot be tried before then.

Once Apple grants the entitlement, uncomment `YAMA_DEVICE_ENTITLEMENTS` in `Config/Local.xcconfig` to enable CarPlay on devices.

With a free account, apps installed on a device expire after 7 days and must be reinstalled from Xcode.

## Commands

```sh
xcodegen                                  # Regenerate Yama.xcodeproj
xcodebuild -scheme Yama -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test -only-testing:YamaTests
Tools/ui-test.sh                          # UI tests against the fake server
```

The UI tests drive the app against `Tools/fake-subsonic`, a small Subsonic server with a music library and a radio library.
They are skipped unless `YAMA_TEST_SERVER` is set, which `Tools/ui-test.sh` does.
The script needs ffmpeg the first time, to generate the test audio.

## License

GNU GPL v3, the same as the web player.
See [LICENSE](LICENSE).
