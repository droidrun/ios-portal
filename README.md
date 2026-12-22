# Autopilot

[![GitHub stars](https://img.shields.io/github/stars/droidrun/ios-autopilot?style=social)](https://github.com/droidrun/ios-autopilot/stargazers)
[![mobilerun.ai](https://img.shields.io/badge/mobilerun.ai-white)](https://mobilerun.ai)
[![Twitter Follow](https://img.shields.io/twitter/follow/mobilerun_ai?style=social)](https://x.com/mobilerun_ai)
[![Discord](https://img.shields.io/discord/1360219330318696488?color=white&label=Discord&logo=discord&logoColor=white)](https://discord.gg/ZZbKEZZkwK)
[![Telegram Support](https://img.shields.io/badge/Telegram-Support-26A5E4?logo=telegram&logoColor=white)](https://t.me/+_r43WkbbyiA1OGUy)

An iPhone and iPad app with one job: talk to ChatGPT while it sees your screen and taps and types for you.
It is the ChatGPT Skydive card from the Android [Mobilerun Portal](https://github.com/droidrun/mobilerun-portal),
on iOS.

<p align="center">
  <img src="static/skydive-card.png" width="440" alt="The ChatGPT Skydive card in Autopilot">
</p>

iOS doesn't let an app see or touch other apps. The app (`App/`) holds the sign-in with ChatGPT, the voice
session (WebRTC: microphone, ChatGPT's voice, the screen as H.264 video, commands over a data channel) and the
session logic, ported from the Android Portal. For the screen and the touches it uses what iOS has for
developers:

- **Touches and keys** go through the phone's own developer services, the ones Xcode uses from a Mac. The
  app reaches them from the phone itself, after a one-time pairing: on the phone from iOS 27, from a Mac
  before that.
- **The screen** is shared with the app the way a video call shares it: you tap **Start Sharing** when a
  session starts.

## Set it up on an iPhone or iPad

You need a Mac with Xcode, signed in (Xcode > Settings > Apple Accounts) to an Apple developer team with the
Network Extensions capability (free personal teams don't have it). Use Xcode 27 for iOS 27 phones; older
phones should work with Xcode 16 or newer. The phone needs iOS 18 or newer and Developer Mode on. Connect
it, unlock it, and run:

```sh
scripts/setup.sh
```

It builds the app, installs it and pairs the phone, which asks you to trust the Mac. It finds the phone and
your team by itself. With more than one of either it lists them and asks which:
`DEVELOPMENT_TEAM=<team id> scripts/setup.sh <device udid>`. Run it again to update the app.

The part that controls the phone is written in Rust. With [Rust](https://rustup.rs) and
`rustup target add aarch64-apple-ios` it is built from source. Without Rust, the build downloads the copy
this repository's CI built from the same source.

Then, in the app, which the phone lists as **Autopilot**:

1. Tap **Sign in with ChatGPT** and sign in with an account that has Skydive.
2. Tap **Talk to ChatGPT** and allow the microphone. The first session asks to add a VPN configuration.
   Every session asks to share the screen: tap **Start Sharing**. The app goes to the home screen and listens.
3. Say what you want done, for example "open Calculator and work out 12 times 34".

The card says **Controls this iPhone directly** once the phone is paired, and from then on no Mac is needed.

From iOS 27 the app can pair by itself, with no Mac: tap **Pair this iPhone** (or **Pair this iPhone again**
in the options), then in Settings > Privacy & Security > Developer Mode tap **Pair with Autopilot** and type
the code from the notification.

The services come with the developer disk image, which a phone that was never used with Xcode doesn't have.
When it's missing, the app downloads it (about 20 MB, once) and loads it, so that session needs the internet
and can take up to a minute to connect. iOS 27.2 keeps the image after a restart.

This has run on iOS 27.2 only. On iOS 18 to 26 the app takes the same route and loads those versions' kind of
disk image, and neither has been tried on a phone. From a Mac those versions take the same touches and keys
once Xcode 27's developer disk image is on the phone; whether they let the app reach the services from the
phone itself isn't known.

The app's id is `com.mobilerun.autopilot.<your team id>`, so it is free on every team. To use another, add
`AUTOPILOT_BUNDLE_ID=<id>` in front of the command. If the build says **No Accounts**, sign in again under
Xcode > Settings > Apple Accounts.

## Use it

The card shows what ChatGPT is doing, and its replies are read aloud. Come back to the app to stop, or to
turn the microphone off. A session ends after 30 minutes, when ChatGPT hangs up, or when you stop sharing the screen.
Taps that ChatGPT plans on one picture of the screen, as on a keypad, run one after another. Anything else
it asks for after an input waits until it has seen the screen again.

English replies are spoken by [Phonon](https://huggingface.co/litert-community/phonon-31m-en) on the device,
through MediaPipe. Its 87 MB model is downloaded once, never over cellular or in Low Data Mode; until it is
there, the best installed system voice speaks. Replies in other languages are read by the system voice in
their own language when a voice for it is installed. An English reply with a word or two of another language
in it, such as a name, stays with Phonon, which reads those words as plain letters. Turn **Read replies
aloud** off in the options to have replies only shown. The microphone stays on while a reply is read, so you can
interrupt. If ChatGPT answers its own voice, choose **While ChatGPT speaks → Pause the microphone** in the
options: it then hears nothing until the reply ends. A reply stops when ChatGPT answers something new: right after a typed instruction, or at its first
words after a pause. Taps after a pause, as between moves in a game, and noise in the room never cut it.

On an iPhone with a Dynamic Island each reply also opens the island for a few seconds, so you can read it
over the app in front. Turn it off with **Show replies in the Dynamic Island** in the options. The Lock
Screen only says that a session is running. The first time, iOS asks there whether to allow Live Activities
from Autopilot: allow it to keep the replies in the island.

## How it controls the phone

iOS has developer services that send touches and keys. Xcode uses them from a Mac; Autopilot uses them
from the phone itself. They refuse connections from the phone's own addresses, so the app brings up a small
VPN that never leaves the phone (`Tunnel/`): it sends anything addressed to `10.7.0.1` straight back. Through
it the app pairs with the phone's RemotePairing service, opens a tunnel, and drives the input service
(`Direct/`, Rust, on [idevice](https://github.com/jkcoxson/idevice)).

ChatGPT sees the screen as video you share with the app. A broadcast extension (`Broadcast/`) passes the
screen to the app, up to 30 frames a second, over a connection inside the phone. Other apps can reach it
too, so first each end proves it holds a key the app keeps in a keychain group only the two share.

`scripts/pair.sh` makes the pairing file and copies it into the app. From iOS 27 the app makes it itself: it
waits on the local network as a computer the phone can pair with (`Direct/src/pair.rs`). The file gives
control of the phone to whoever holds it. It stays inside the app, out of backups, and the script deletes its
own copy. Delete the app to remove it.

What to know:

- The VPN is on only during a session, and shows the VPN icon. iOS runs one VPN at a time, so another VPN
  app is switched off while a session runs.
- The services also refuse connections that come over cellular, and iOS counts the VPN as whatever network
  the phone is on. So on cellular a session starts with a shortcut that turns Cellular Data off for a few
  seconds, lets the app connect, and turns it back on: iOS lets no app switch it. You add the shortcut once,
  and the app shows how the first time you start on cellular. The developer disk image has to be on the phone
  by then, so start the first session on Wi-Fi, where no shortcut is needed. The shortcut has run in a
  Simulator only: a start on a phone that is on cellular hasn't been tried.
- Typing presses keys as a US hardware keyboard would, Option combinations included: English letters,
  digits, symbols, and accented letters such as é, ü, ñ and ç. Text in other scripts, and emoji, goes in
  from the clipboard instead: it replaces what you had copied, and iOS asks whether to allow the paste
  unless the app being typed into has Paste from Other Apps set to Allow in Settings.
- The screen is shared only during a session, and iOS shows its red recording mark meanwhile. A session
  that isn't given the screen within a minute ends, and one whose sharing you stop ends with it. When a
  session ends the sharing ends with it, and the recording mark goes out about five seconds later.
- The developer services can show the screen too, but not well enough: a screenshot takes most of a
  second, and while they stream video iOS silences every app's microphone, as it does for iPhone Mirroring.
- Developer Mode must stay on.
- The developer disk image is the copy of Xcode's that other tools use too
  ([doronz88/DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage)), fixed to one version and
  checked by hash. Apple signs each load for the phone, as it does for Xcode.
- Mac shortcuts for system actions (Cmd+H, Cmd+Tab, Cmd+Space) and swipes up from the bottom edge do
  nothing when they come from these services, so the app presses the Home button instead: once for home,
  twice for the app switcher.

`Direct/target/release/skydive-probe`, built with `cargo build --release` in `Direct/`, checks a paired phone from a
Mac over the network with a pairing file: it runs input steps and takes screenshots.

## Run it on a Simulator

A Simulator has none of those services, so there a control runner (`Runner/`) sees and touches the screen:
an XCTest UI-test bundle that takes screenshots and synthesizes touches and typing, the way WebDriverAgent
does. It listens on `127.0.0.1:6643` only, and answers only the app, to which it hands a token.

```sh
scripts/simulator.sh "iPhone 17 Pro"
```

This builds the app and the runner, starts the runner on that Simulator and opens the app. Keep it running:
`Ctrl-C` stops the runner. Sign in and talk as on a phone; nothing asks for a VPN or the screen. While the
runner runs, the Simulator shows "Automation Running".

## Home, back and the app switcher

A phone does these with a button or an edge swipe, and ChatGPT is told it drives a Mac, so the app turns
what it asks for into the phone's action:

| ChatGPT asks for | The phone does |
|---|---|
| Cmd+H, Cmd+Q, Cmd+M, the Home key, or a drag up from the bottom edge | Home screen |
| Cmd+Tab, Ctrl+Up, or a drag up from the bottom edge that pauses before letting go | App switcher |
| Cmd+[, or a drag in from the left edge | Back |
| Cmd+Space | Search |
| A drag down from the top edge | Notification Center, or Control Center from the right corner |
| Volume up or down keys | Volume buttons (not on a Simulator) |

Closing an app means leaving it. To quit one for good, ChatGPT opens the app switcher and swipes its card
away, as you would. Locking the phone isn't offered: it would end the session.

## Limits

- There is no App Store build: the app is built from a Mac, and on iOS 18 to 26 also paired from one.
- No drawing on screen: iOS can't draw over other apps, so the session doesn't offer it to ChatGPT, and
  refuses the lines and boxes it sends anyway. Text it places on screen is read aloud instead.
- The phone stays awake while a session runs. If you lock it yourself, ChatGPT sees a black screen until
  you unlock it.
- Saying "stop talking" doesn't stop a reply that is being read: ChatGPT doesn't know its text is spoken.
  Stop the session or turn the volume down.
- Portrait only. The finger goes down when ChatGPT presses and stays down, except for swipes from a screen
  edge, which are played back when it lets go. On a Simulator every press or drag is played back that way,
  so a menu that opens on a long press shows only afterwards.
- Hardware-key shortcuts (Cmd+A, arrows) need a text field that takes hardware keys.
- Replies are played outside WebRTC's voice processing, so the microphone picks them up while it stays on.
  ChatGPT didn't answer its own voice in testing; pausing the microphone rules it out, but then anything
  said during a reply is lost.

## Develop

```sh
xcodebuild test -project Autopilot.xcodeproj -scheme Autopilot -destination "platform=iOS Simulator,name=iPhone 17 Pro"
```

The unit tests cover the session logic, starting on cellular, key parsing, system actions, picture stamps,
signaling, the direct backend's key map, and the frames of a shared screen. `cargo test --lib` in `Direct/`
covers how finger paths are smoothed.

A debug build launched with `SKYDIVE_DIRECT_CHECK=1` checks direct control on the phone: it goes home, opens
search, types and clears, opens the app switcher and Control Center, and notes how each step went and how
loud the microphone was in the app's `Documents/direct-check.txt`.

Don't judge speed or smoothness while a log stream from a Mac (Console, `idevicesyslog`) is attached to the
phone: the stream alone keeps more than one of its cores busy and makes its animations stutter.

The session writes each command ChatGPT sent and its result to the phone's log (subsystem
`com.mobilerun.autopilot`), without typed text or single characters.
