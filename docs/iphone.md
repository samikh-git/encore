# iPhone

The iPhone version runs on the phone alone, with your own OpenRouter key. This page summarises how it works and how to build it. [ios/README.md](../ios/README.md) has the full details, and [ios/PLAN.md](../ios/PLAN.md) says what is proven.

It is early. It has been used on an iPhone 16 Pro. Encore's own VPN has never run on an iPhone, no spoken interruption inside a running task has been recorded, faster repeats from learning are not shown, and many cases are untried.

## How it works

Encore pairs with its own phone. A local VPN, a network route that only turns the phone's traffic back to itself, lets Encore use Apple's developer controls to watch the screen, tap and type. You ask by typing or by voice. Each step is checked and carried out while the model is still writing the next one. A task has at most 40 steps.

- **Voice:** tap Talk once and it stays on, also in other apps. The phone turns speech into text itself. "Stop" stops. Anything else you say during a task is added to it, and an earlier OK no longer counts.
- **Memory:** plain notes in Settings › Memory, which you can edit. They are separate from the Mac's.
- **Dynamic Island:** shows what Encore is doing, with Stop, and "Allow once" or "No" when it needs you.
- **The key from your Mac:** on the Mac, Settings › Model › **Send to iPhone** shows a code. On the phone, **Get key from Mac** scans it. The code doesn't hold the key, works once and lasts two minutes. The key travels encrypted over your own Wi-Fi. A real key sent this way has not been checked.
- Opening Encore while it works pauses it. Locking the iPhone stops it.

## Sharing the screen

Talk asks once, through Apple's own panel, to share the screen. That way the microphone stays on, so you can speak during a task. The faster developer video silences the microphone, so only typed requests use it. With Talk on but nothing shared, Encore looks at single screenshots, which is slower. Sharing ends when the iPhone locks.

## Safety on the phone

`Brain/Safety.swift` follows the Mac's [rules](safety.md) and word lists. The phone reads the words in the screenshot itself. Unsure steps get a second AI check. Sending something you asked for is announced for 3 seconds first. Paying, deleting for good and security changes ask. Password apps are never pictured or opened.

## Install

You need an iPhone on iOS 27, and a Mac with Xcode 27. A free Apple account is enough. In the project folder:

```bash
./install.sh iphone
```

It asks for what it needs first, then builds:

1. It finds your iPhone, and tells you how to connect it, trust the Mac and turn on Developer Mode.
2. It uses the Apple account in Xcode, or opens Xcode so you can sign in.
3. It gets Rust and XcodeGen if they are missing, builds Encore and installs it.
4. It helps you set up Clash Mi, a free VPN app that brings Encore back to its own phone.
5. It opens Encore, which shows the last steps: pair the iPhone once and enter your OpenRouter key.

With a free account, Encore stops opening after 7 days. Run the command again before then, or to update. Your notes and key stay. The build log is `ios/build/install.log`.

**This installer hasn't been tried from start to finish on a real iPhone.** It was tested with stand-ins for Apple's tools, and in parts for real. See [ios/README.md](../ios/README.md#install).

## Build by hand

For development, or to use Encore's own VPN. You need an iPhone on iOS 27 in Developer Mode, macOS 26.6 or later, Xcode 27, Rust and XcodeGen.

| Build | Apple account | Local VPN |
|---|---|---|
| `Tools/prepare.sh` | Paid membership | Encore's own, never yet run on an iPhone |
| `Tools/prepare.sh free` | Free, reinstall every 7 days | Another VPN app that returns 10.7.0.1 to the phone. Clash Mi was used |

The script builds the Rust library and creates `Encore.xcodeproj`. The first run needs `ENCORE_FETCH=1` to download the pinned Rust packages. Then:

```bash
cd ios && Tools/prepare.sh free
xcodebuild -project Encore.xcodeproj -scheme Encore -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath build/signed -allowProvisioningUpdates build
xcrun devicectl device install app --device <device> build/signed/Build/Products/Debug-iphoneos/Encore.app
```

`Local.xcconfig` holds your signing team and isn't shared. Don't kill or relaunch Encore during a task: doing so several times left iOS's accessibility helper not answering until a restart.

For debug builds there are environment switches for testing on the phone. Some cost money. See [Testing on the phone](../ios/README.md#testing-on-the-phone).

## Keep runs

Off unless you turn on Settings › **Keep runs**. The phone then keeps your last 100 requests with each step, the safety decisions and how each task ended. It keeps no pictures, screen text, answer text, or typed text your request didn't say. Names of what was tapped can still be private.

With Raindrop Workshop (a local viewer for agent runs) running on your Mac, fetch new runs from `ios/`:

```bash
uv run Tools/runs.py
```

The iPhone has to be unlocked. The runs go to Workshop at `127.0.0.1:5899`, not to Raindrop's servers.
