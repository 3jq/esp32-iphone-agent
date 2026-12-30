# Phone Panel for iPhone

Sends the iPhone's screen to the [panel](../cli/panel/README.md) over Wi-Fi, so that the board only carries taps and
typing. It also saves photos and videos that you send from the panel into Photos. The phone's own video chip compresses the picture (H.264, up to 1280 pixels tall, up to 60 pictures a second).
The connection goes straight from the phone to the computer and is encrypted; nothing passes through a server.

It needs iOS 15 or later, so an iPhone 6s, 7 or the first SE is enough.

Based on [ESP32 iPhone Agent](https://github.com/onehumanbeing/esp32-iphone-agent) by Henry Yuan, MIT licensed.

## Install with a free Apple account

With a free account the app stops opening after 7 days and has to be installed again; the pairing is kept. A free
account is limited to 3 iPhones. A paid one makes this a year, and allows TestFlight.

### Without Xcode

For Macs that cannot run an Xcode for the iPhone's iOS (Xcode 27 needs Apple silicon), and for Windows. GitHub builds
the app, for free in a public repository.

1. In your fork on GitHub: Actions, **Phone Panel iPhone app**, the newest run, Artifacts, **PhonePanel**. A push that
   changes `ios-app` starts a run, and so does **Run workflow**. Unzip the download to get `PhonePanel.ipa`.
2. Install a program that signs apps with your own Apple account. [Sideloadly](https://sideloadly.io) says it supports
   iOS 27 and macOS 10.12 or later. Such a program asks for the Apple account's password: prefer a second Apple account
   made for this to your main one.
3. Connect the iPhone by cable, choose the .ipa and install it. Leave the options that remove extensions off: the
   extension is what sends the screen.
4. On the iPhone, trust the account in Settings, General, VPN & Device Management. From iOS 16 on, also turn on
   Settings, Privacy & Security, Developer Mode; the phone restarts.

If the app says **Installed incompletely**, the program left the extension out.

### With Xcode

You need a Mac with Xcode 16 or later that supports the iPhone's iOS.

1. In Xcode, Settings, Accounts, sign in with your Apple account.
2. Open `PhonePanel.xcodeproj`. If Xcode asks for a team, choose yours under Signing & Capabilities, for both
   **PhonePanel** and **Broadcast**. To set it once for both, write `DEVELOPMENT_TEAM = <your team id>` to
   `Config/Local.xcconfig`.
3. Connect the iPhone, turn on its Developer Mode (iOS 16 and later: Settings, Privacy & Security), choose it at the
   top of the window and press Run.
4. Trust the account on the iPhone in Settings, General, VPN & Device Management.

## Use

1. In the panel, choose the phone and click **iPhone app**.
2. In the app, scan the code. Allow the camera and the local network when the iPhone asks.
3. Tap **Start**, then **Start Broadcast**. The panel switches to the app's picture by itself; Screen Mirroring to the
   board can stay off.

iOS shows a red mark while the screen is broadcast. Once it has been started from the app, the broadcast also starts
from Control Center: hold Screen Recording and choose Phone Panel. Only a tap on the phone can start it, not the app by
itself. When the broadcast stops, the panel has its board open the app and tap: the app's whole screen turns into the Start
button for that. Auto recovery in the panel switches this off.

Locking the phone ends the broadcast.

### Photos and videos

Tap **Allow saving to Photos** at the top of the app once and allow it. The app may then add to Photos but never look at
what is there. Until then the panel keeps the files. Answer iOS's question when it comes: it lies where the panel presses
Start Broadcast, so the panel cannot start the screen until it is gone.

After that, files arrive in whatever app you are while the screen is broadcast, and without a broadcast while Phone Panel
is open. If iOS does not let the broadcast save them, open Phone Panel: then the app does it. The app says **Saving** and the file's name while one comes in. It takes JPEG, PNG, HEIC, MP4 and MOV and leaves
200 MB free on the iPhone. After a lost connection a file goes on where it was.

If you said no, iOS does not ask again: tap **Open Settings** in the app and allow Photos there. iOS closes the app when
you change it, and the broadcast can end with it.

The phone keeps trying while the panel is not running or the computer sleeps, and connects again by itself.

## How it works

| Part | |
| --- | --- |
| `App/` | The one screen: scan the code, start, say what is wrong |
| `App/Front.swift` | Tells the panel while the app is in front, so that the board can start a broadcast without seeing the screen; asks for Photos |
| `Broadcast/` | The broadcast extension that iOS runs (ReplayKit), in a process with little memory |
| `Shared/Handover.swift` | How the app gives the extension the pairing: inside the phone, without an App Group, which installers can drop |
| `Shared/Streamer.swift` | Pictures in, connection out. A slow network costs pictures, never delay |
| `Shared/ScreenEncoder.swift` | H.264 from the video chip (VideoToolbox) |
| `Shared/PanelLink.swift` | The encrypted connection; the protocol is described in `cli/internal/proto/broadcast.go` |
| `Shared/MediaReceiver.swift` | Takes a photo or video in pieces into a temporary file and checks it; the messages are in `cli/internal/proto/media.go` |
| `Shared/PhotoLibrary.swift` | Moves the file into Photos, from the extension or, if iOS does not let it, from the app |
| `Tests/` | Tests, and a sender for a Mac: the encoder and the connection with a moving test picture |

Apple marks ReplayKit's broadcasts as deprecated from iOS 27 on, in favour of ScreenCaptureKit. `Shared/` knows nothing
about ReplayKit, so a move only changes `Broadcast/`.

To test without a phone, build the sender. Alone it runs the tests; with a pairing link from a panel it sends its picture
for that many seconds and puts photos and videos from the panel into a temporary folder. `front` at the end adds the app
in front, and the broadcast then says that it cannot save:

```sh
swiftc -swift-version 5 -O Shared/*.swift Tests/*.swift -o /tmp/sender
/tmp/sender
/tmp/sender 'phonepanel://pair?…' 12
/tmp/sender 'phonepanel://pair?…' 60 front
```
