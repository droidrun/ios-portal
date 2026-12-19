# Skydive for iOS

An iPhone and iPad app with one job: talk to ChatGPT while it sees your screen and taps and types for you.
It is the ChatGPT Skydive card from the Android [Mobilerun Portal](https://github.com/droidrun/mobilerun-portal),
on iOS.

iOS doesn't let an app see or touch other apps, so Skydive comes in two parts:

- **The app** (`App/`): sign-in with ChatGPT, the voice session (WebRTC: microphone, ChatGPT's voice, the
  screen as H.264 video, commands over a data channel) and the session logic, ported from the Android Portal.
- **The control runner** (`Runner/`): an XCTest UI-test bundle that takes screenshots and synthesizes
  touches and typing for the app, the way WebDriverAgent does. A Mac with Xcode starts it, or on a paired
  phone the app does. It listens on `127.0.0.1:6643` only, and answers only the app, with which it shares
  a token.

The runner is a plain screen-and-input service, so another voice or vision model can drive the phone through it too.

After a one-time pairing from a Mac the app needs no Mac again. On iOS 27 and later it then controls the
phone by itself, with no runner: see [Without the runner](#without-the-runner-ios-27). Below iOS 27 it
[starts the runner itself](#the-runner-without-a-mac).

## Run it on a Simulator

Needs Xcode 16 or newer, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) only if you change `project.yml`.

```sh
scripts/simulator.sh "iPhone 17 Pro"
```

This builds the app and the runner, starts the runner on that Simulator and opens the app, which the
phone lists as **iOS Portal**. Keep it running:
`Ctrl-C` stops the runner. Then in the app:

1. Tap **Sign in with ChatGPT** and sign in with an account that has Skydive.
2. Tap **Talk to ChatGPT** and allow the microphone. The app goes to the home screen and listens.
3. Say what you want done, for example "open Calculator and work out 12 times 34".

The card shows what ChatGPT is doing, and its replies are read aloud. Come back to the app to stop, or to
turn the microphone off. A session ends after 30 minutes, when ChatGPT hangs up, or when the runner stops.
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
from iOS Portal: allow it to keep the replies in the island.

## Run it on an iPhone or iPad

Connect the device, unlock it, and turn on Developer Mode. Then:

```sh
DEVELOPMENT_TEAM=<your team id> scripts/device.sh <device udid>
```

If `com.mobilerun.skydive` is taken for your team, add `SKYDIVE_BUNDLE_ID=<your own id>`.
The runner keeps working while the phone is unplugged, until it is stopped or the phone restarts.

Device builds need the Network Extensions capability on your team (free personal teams don't have it) and
[Rust](https://rustup.rs) with `rustup target add aarch64-apple-ios`, for the direct-control library below.
The app and its screen-sharing extension also share an app group, `group.<bundle id>`, which Xcode adds to
your team by itself. If `xcodebuild` says **No Accounts** although Xcode is signed in, pick your team for
each target in Xcode and build there once: the command line then finds the profiles Xcode made.

### The runner without a Mac

Once the phone is paired (`scripts/pair.sh`, described below), the app starts the runner itself. When a
session begins it reaches the phone's own test service through its on-phone VPN and the pairing file, and
has it launch the installed runner the way Xcode does from a Mac. That takes about a second, and the card
says **Starts its control runner when you talk**. iOS ends a runner about half a minute after whoever
started it lets go, so the app holds the connection, and the VPN, for the whole session; when the session
ends the runner stops and "Automation Running" goes with it.

This has run on iOS 27.2 only, where a development switch makes a phone that could be controlled directly
use the runner (see [Develop](#develop)). It hasn't been tried on iOS 26 or older, where pairing and the
tunnel may work differently.

## Without the runner (iOS 27)

iOS 27 has developer services that send touches and keys and stream the screen. Xcode's Device Hub uses them
from a Mac; Skydive uses them from the phone itself. They refuse connections from the phone's own addresses,
so the app brings up a small VPN that never leaves the phone (`Tunnel/`): it sends anything addressed to
`10.7.0.1` straight back. Through it the app pairs with the phone's RemotePairing service, opens a tunnel, and
drives the touch and keyboard services (`Direct/`, Rust, on [idevice](https://github.com/jkcoxson/idevice)).

ChatGPT sees the screen as video you share with the app, the way a video call shares it. When a session
starts iOS shows its Screen Sharing sheet: tap **Start Sharing**. A broadcast extension (`Broadcast/`) then
passes the screen to the app, up to 30 frames a second, through a folder the two share.

Set up once, with the phone connected and unlocked, and the app installed:

```sh
scripts/pair.sh <device udid>
```

The phone asks you to trust the Mac; the script then copies a pairing file into the app. The first session
asks to add a VPN configuration, and every session asks to share the screen. After that the app shows
**Controls this iPhone directly** and needs no Mac.
The runner is still used on the Simulator, on iOS below 27, and when no
pairing file is there. A paired phone below iOS 27 starts it by itself.

The pairing file gives control of the phone to whoever holds it. It stays inside the app, out of backups, and
`scripts/pair.sh` deletes its own copy. Delete the app to remove it.

What to know:

- The VPN is on only during a session, and shows the VPN icon. iOS runs one VPN at a time, so another VPN
  app is switched off while a session runs.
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
- Mac shortcuts for system actions (Cmd+H, Cmd+Tab, Cmd+Space) and swipes up from the bottom edge do
  nothing when they come from these services, so Skydive presses the Home button instead: once for home,
  twice for the app switcher.

`Direct/target/release/skydive-probe`, built with `cargo build --release` in `Direct/`, checks a paired phone from a
Mac over the network with a pairing file: it runs input steps and takes screenshots.

## Home, back and the app switcher

A phone does these with a button or an edge swipe, and ChatGPT is told it drives a Mac, so Skydive turns
what it asks for into the phone's action:

| ChatGPT asks for | The phone does |
|---|---|
| Cmd+H, Cmd+Q, Cmd+M, the Home key, or a drag up from the bottom edge | Home screen |
| Cmd+Tab, Ctrl+Up, or a drag up from the bottom edge that pauses before letting go | App switcher |
| Cmd+[, or a drag in from the left edge | Back |
| Cmd+Space | Search |
| A drag down from the top edge | Notification Center, or Control Center from the right corner |
| Volume up or down keys | Volume buttons (direct control only) |

Closing an app means leaving it. To quit one for good, ChatGPT opens the app switcher and swipes its card
away, as you would. Locking the phone isn't offered: it would end the session.

## Limits

- On a phone that isn't paired the runner has to be started from a Mac each time. There is no App Store
  build.
- While the runner runs, iOS shows "Automation Running" on screen. Apps can't hide it; it goes away when
  the runner stops: with the session if the app started it, else with `Ctrl-C` on the Mac or by holding
  both volume buttons on the phone.
- No drawing on screen: iOS can't draw over other apps, so the session doesn't offer it to ChatGPT, and
  refuses the lines and boxes it sends anyway. Text it places on screen is read aloud instead.
- With direct control the phone stays awake while a session runs. If you lock it yourself, or with the
  runner when Auto-Lock does, ChatGPT sees a black screen until you unlock it.
- Saying "stop talking" doesn't stop a reply that is being read: ChatGPT doesn't know its text is spoken.
  Stop the session or turn the volume down.
- Portrait only. With the runner a press or drag is played back in one go when ChatGPT lets go, so a menu
  that opens on a long press shows only afterwards. With direct control the finger goes down when ChatGPT
  presses and stays down, except for swipes from a screen edge, which are still played back at the end.
- Hardware-key shortcuts (Cmd+A, arrows) need a text field that takes hardware keys.
- Replies are played outside WebRTC's voice processing, so the microphone picks them up while it stays on.
  ChatGPT didn't answer its own voice in testing; pausing the microphone rules it out, but then anything
  said during a reply is lost.

## Develop

```sh
xcodegen generate   # after changing project.yml
xcodebuild test -project Skydive.xcodeproj -scheme Skydive -destination "platform=iOS Simulator,name=iPhone 17 Pro"
```

The unit tests cover the session logic, key parsing, system actions, picture stamps, signaling, the direct
backend's key map, and the frames of a shared screen. `cargo test --lib` in `Direct/`, after
`scripts/idevice.sh`, covers how finger paths are smoothed.

A debug build launched with `SKYDIVE_DIRECT_CHECK=1` checks direct control on the phone: it goes home, opens
search, types and clears, opens the app switcher and Control Center, and notes how each step went and how
loud the microphone was in the app's `Documents/direct-check.txt`.

Launched with `SKYDIVE_USE_RUNNER=1`, a debug build uses the runner on a phone that could be controlled
directly. With `SKYDIVE_RUNNER_CHECK=1` as well it checks the runner it starts itself: it takes pictures
through it, the second after 40 seconds, goes home, swipes, and stops it, with notes in
`Documents/runner-check.txt`.

`scripts/idevice.sh`, which the build runs, fetches idevice at the commit the library builds against into
`Direct/vendor` and applies `Direct/idevice.patch`: upstream starts a test runner only over a connection
it opens itself, and the patch lets it use the tunnel the app already has.

Don't judge speed or smoothness while a log stream from a Mac (Console, `idevicesyslog`) is attached to the
phone: the stream alone keeps more than one of its cores busy and makes its animations stutter.

The session writes each command ChatGPT sent and its result to the phone's log (subsystem
`com.mobilerun.skydive`), without typed text or single characters.
