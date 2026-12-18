# Skydive for iOS

An iPhone and iPad app with one job: talk to ChatGPT while it sees your screen and taps and types for you.
It is the ChatGPT Skydive card from the Android [Mobilerun Portal](https://github.com/droidrun/mobilerun-portal),
on iOS.

iOS doesn't let an app see or touch other apps, so Skydive comes in two parts:

- **The app** (`App/`): sign-in with ChatGPT, the voice session (WebRTC: microphone, ChatGPT's voice, the
  screen as H.264 video, commands over a data channel) and the session logic, ported from the Android Portal.
- **The control runner** (`Runner/`): an XCTest UI-test bundle, started from a Mac with Xcode, that takes
  screenshots and synthesizes touches and typing for the app, the way WebDriverAgent does. It listens on
  `127.0.0.1:6643` only, and answers only the app, which it gives a token when it launches it.

The runner is a plain screen-and-input service, so another voice or vision model can drive the phone through it too.

## Run it on a Simulator

Needs Xcode 16 or newer, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) only if you change `project.yml`.

```sh
scripts/simulator.sh "iPhone 17 Pro"
```

This builds the app and the runner, starts the runner on that Simulator and opens Skydive. Keep it running:
`Ctrl-C` stops the runner. Then in the app:

1. Tap **Sign in with ChatGPT** and sign in with an account that has Skydive.
2. Tap **Talk to ChatGPT** and allow the microphone. Skydive goes to the home screen and listens.
3. Say what you want done, for example "open Calculator and work out 12 times 34".

The card shows what ChatGPT is doing, and its replies are read aloud. Come back to Skydive to stop, or to
turn the microphone off. A session ends after 30 minutes, when ChatGPT hangs up, or when the runner stops.

English replies are spoken by [Phonon](https://huggingface.co/litert-community/phonon-31m-en) on the device,
through MediaPipe. Its 87 MB model is downloaded once, never over cellular or in Low Data Mode; until it is
there, the best installed system voice speaks. Replies in other languages are read by the system voice in
their own language when a voice for it is installed. The microphone pauses while a reply is read, so ChatGPT
doesn't hear itself. In the options, **While ChatGPT speaks → Keep listening** leaves it on so you can
interrupt. A reply stops when ChatGPT answers something new: right after a typed instruction, or at its first
words after a pause. Taps after a pause, as between moves in a game, and noise in the room never cut it.

## Run it on an iPhone or iPad

Connect the device, unlock it, and turn on Developer Mode. Then:

```sh
DEVELOPMENT_TEAM=<your team id> scripts/device.sh <device udid>
```

If `com.mobilerun.skydive` is taken for your team, add `SKYDIVE_BUNDLE_ID=<your own id>`.
The runner keeps working while the phone is unplugged, until it is stopped or the phone restarts.

## Limits

- The runner has to be started from a Mac each time; there is no App Store build.
- While the runner runs, iOS shows "Automation Running" on screen. Apps can't hide it; it goes away when
  the runner stops (`Ctrl-C`, or hold both volume buttons on the phone).
- No drawing on screen: iOS can't draw over other apps, so the session doesn't offer it to ChatGPT.
- Portrait only. A drag is played back in one go when ChatGPT lets go.
- Hardware-key shortcuts (Cmd+A, arrows) need a text field that takes hardware keys.
- Keep listening counts on echo cancellation, but replies are played outside WebRTC's voice processing, so
  the phone may hear them.

## Develop

```sh
xcodegen generate   # after changing project.yml
xcodebuild test -project Skydive.xcodeproj -scheme Skydive -destination "platform=iOS Simulator,name=iPhone 17 Pro"
```

The unit tests cover the session logic, key parsing, picture stamps and signaling.
