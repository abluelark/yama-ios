# Yama for iOS

Yama for iOS is a native iPhone and CarPlay player for gonic and other Subsonic/OpenSubsonic-compatible servers.
It is the companion to the [Yama web player](https://github.com/abluelark/yama).
Built with SwiftUI, Swift 6 strict concurrency, AVFoundation, and the CarPlay framework.
There are no third-party dependencies.

## Features

- Browse albums (recently added, recently played, most played, random, A-Z), artists, and search.
- Library picker for servers with more than one music folder.
- Background playback with lock screen, Control Center, and headphone controls.
- Plays are reported to the server after half a track or four minutes of listening, like the web player.
- CarPlay: Recent, Played, Top, and Artists tabs, album track lists, Shuffle All, and the system Now Playing screen.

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
To try CarPlay, run Yama in the Simulator and choose **I/O > External Displays > CarPlay**.

Once Apple grants the entitlement, uncomment `YAMA_DEVICE_ENTITLEMENTS` in `Config/Local.xcconfig` to enable CarPlay on devices.

With a free account, apps installed on a device expire after 7 days and must be reinstalled from Xcode.

## Commands

```sh
xcodegen                                  # Regenerate Yama.xcodeproj
xcodebuild -scheme Yama -destination 'platform=iOS Simulator,name=iPhone 17' test
```

## License

GNU GPL v3, the same as the web player.
See [LICENSE](LICENSE).
