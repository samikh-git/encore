# Encore for iPhone

You ask for something, typed or spoken. Encore watches the screen as live video, and carries out each step the AI
writes while the next one is still coming. It runs on the phone alone, with your own OpenRouter key.

- **Live screen:** `PhoneControl/LiveScreen.swift`. Every picture has a time, so an old one never passes for a new
  one. When the video can't keep up, it jumps ahead, and Encore takes a screenshot instead.
- **Memory:** plain notes in Settings › Memory, which you can edit. After a task the AI reviews the log beside
  your next request. No recorded taps. The AI is told to leave private content out, and the app refuses a note from
  the review that has screen positions, links, email addresses or what looks like a password or long number.
- **Voice:** tap Talk once and it stays on, in other apps too, until you turn it off. The phone turns speech into text
  itself, with two readers, one of which knows your names. Between tasks, the AI gets the text of what was heard and
  decides whether it was meant for Encore. Starting with "Encore" skips that check, but isn't needed. "Stop" stops, and
  anything else you say during a task is added to it, as a correction or addition.
- **Names:** in Settings › Names, type names that speech should get right, and optionally turn on Use contacts.
  Your contacts stay on the phone. Only names that sound like something you said go to the AI.
- **Talking during a task:** iOS allows the microphone or the live picture, not both. Encore can't hear you while it works, so use the
  Stop button. It listens again at a question and at the end, for which it comes to the front for a moment. A task you start by voice
  from another app keeps the microphone and looks at single pictures, which is slower.
- **Talk back:** off unless you turn it on in Settings › Talk back. It reads only questions, answers and
  problems, shortened, and says when a task is done if you turn that on too. It speaks only while you are talking with
  Encore. Choose a voice on the iPhone, or any speech model at OpenRouter with its voice, speed and style.

- **Dynamic Island:** what Encore is doing, with Stop, and "Allow once" or "No" when it needs you.
- **Safety:** `Brain/Safety.swift` follows the Mac's rules and word lists. The phone reads the words in
  the screenshot itself, so the rules don't depend on what the AI says a button is. An unsure step gets
  a second AI check, and paying, deleting for good and security changes always ask.
- **Private apps:** password apps are never pictured or opened. The list is in `Brain/Safety.swift`.
- **Opening Encore while it works** pauses it.
- **The key from your Mac:** Settings › Model › Send to iPhone on the Mac shows a code. Get key from Mac on the phone
  (on the first key screen, or in Settings › AI) scans it.
  The code never holds the key, works once and lasts two minutes. The key travels encrypted over your own Wi-Fi.
- **Settings on the phone:** AI, Talk back, Names, Memory and Connection (the tap test).

## What leaves the phone

This goes to OpenRouter and the company behind the model, using your key:

- pictures of the screen while Encore works, and the words the phone read in them
- what you ask, what you add or answer, and your memory notes
- with voice on, the text of what the microphone hears between tasks, including talk that wasn't meant for Encore.
  The sound itself stays on the phone.
- names from your list or contacts that sound like what you said
- with learning on, a log of recent tasks for the review
- with an OpenRouter voice, the words Encore speaks, which also go to the company behind the voice

Settings › AI › Private providers only asks for companies that say they neither keep nor train on what they get.

## Build

Needs an iPhone on iOS 27 in Developer Mode, macOS 26.6 or later, Xcode 27, Rust and XcodeGen.

| Build | Apple account | Local VPN |
|---|---|---|
| `Tools/prepare.sh` | paid membership | Encore's own (`Route`) |
| `Tools/prepare.sh free` | free, reinstall every 7 days | another VPN app that returns 10.7.0.1 to the phone |

- `App`: the screens, the assistant's loop, and the tap test
- `Brain`: the AI, the steps it can take, the safety rules, reading the screen
- `Island`: the Dynamic Island and Lock Screen
- `PhoneControl`: pairing, connecting, screenshots, taps and typing
- `Route`: the local VPN, which only turns packets from this phone back to it
- `Native`: the Rust library that speaks to Apple's developer services
- `Tests/run.sh`: checks that need no phone
- `Tools/words.py`: copies the risky-word lists from the Mac agent

If Apple's control files are missing (a restart can remove them), the app offers to install them. It
downloads 20.5 MB from a community mirror, refuses any file that differs from the one Apple ships with
Xcode 27.3, and asks Apple to approve them for this iPhone. For a newer version, change the digests in
`PhoneControl/FlightAssets.swift` and `Native/RoamRunDevice/src/Image.rs` together.

`Local.xcconfig` holds the signing team and isn't shared. The position of the 5 key in
`App/PhoneTest.swift` was measured on an iPhone 16 Pro with Calculator in Scientific mode.

## Testing on the phone

For developers. A debug build can be started from the Mac with environment switches:

    xcrun devicectl device process launch --device <device> -e '{"ENCORE_RUNS":"10"}' <bundle id>

Results go to files in the app's Documents folder.

Let a run end before you start the next one. Killing Encore in the middle of tasks several times made iOS's
accessibility helper stop answering until the iPhone was restarted.

Written to `Documents/runs.txt`:

- `ENCORE_RUNS`: repeat the tap test, 1 to 20 times

Written to `Documents/script.txt`:

- `ENCORE_SCRIPT`: run the real assistant with AI answers written in advance, one a line
- `ENCORE_OPINION`: with `ENCORE_SCRIPT`, the fixed answer of the second safety check
- `ENCORE_ASK`: give the real AI this request. It uses the saved key, so it costs money
- `ENCORE_HEAR`: ask the real AI which lines were meant for Encore. Also uses the key and costs money
- `ENCORE_SAY`: have the iPhone read lines to itself and report what both speech readers make of them
- `ENCORE_NAMES`: with `ENCORE_SAY`, the names to listen for
- `ENCORE_VOICES`: time OpenRouter voices without playing sound, one `model|voice` a line. Costs money
- `ENCORE_KEEP`: with `ENCORE_VOICES`, keep and reuse the recordings
- `ENCORE_CODE`: fetch a made-up key from the Mac using the code's text, without the camera
- `ENCORE_CHECK`: with `ENCORE_CODE`, also have OpenRouter check that key
- `ENCORE_WATCH`: measure the live screen video

Other switches:

- `ENCORE_PAGE`: open on `settings`, `memory` or `voice`
- `ENCORE_PART`: with `ENCORE_PAGE=settings`, open the `ai` or `names` page
- `ENCORE_INFO`: open the information popovers by themselves
- `ENCORE_STILL`: work from screenshots, without the live video
