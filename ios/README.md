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
- **Talking during a task:** Talk asks once to share the screen through Apple's own panel (`App/ScreenShare.swift`). That picture leaves
  the microphone on, so you can say "stop" or "no, the other one" at any moment. The faster developer picture silences the microphone, so
  only typed requests use it. With Talk on but nothing shared, Encore looks at single screenshots, which is slower. Sharing ends when the
  iPhone locks.
- **Changing your mind:** new words end the current round, not the task, and also a message that is about to be sent. An earlier OK no longer
  counts. The newest wish goes first in the safety check (`Brain/Wish.swift`).
- **Without the AI:** "open Gmail" and "go home" (`Direct` in `Brain/Wish.swift`).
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
- **Settings on the phone:** AI, Talk back, Names, Memory, Connection (the tap test) and Keep runs.
- **Runs in Raindrop Workshop:** see [below](#runs-in-raindrop).

## What leaves the phone

This goes to OpenRouter and the company behind the model, using your key:

- pictures of the screen while Encore works, and the words the phone read in them
- what you ask, what you add or answer, and your memory notes
- with voice on, the text of what the microphone hears, also during tasks, including talk that wasn't meant for Encore. Whether it was meant is always
  decided by the usual DeepSeek model, also when you chose another one.
  The sound itself stays on the phone.
- names from your list or contacts that sound like what you said
- with learning on, a log of recent tasks for the review
- with an OpenRouter voice, the words Encore speaks, which also go to the company behind the voice

Settings › AI › Private providers only asks for companies that say they neither keep nor train on what they get.

## Runs in Raindrop

To see what Encore did and why something went wrong. Off unless you turn on Settings › Keep runs. Then the iPhone keeps your last 100 requests:

- what you asked, corrections, Encore's questions and your answers
- each step, with the name of what it tapped, its result and how long it took
- what the safety check decided, how the task ended, and technical problems

It never keeps pictures, the words read on screen, the text of an answer, or typed text that your request didn't say. Requests, names of what
was tapped, and the short summary at the end can still be private.

With Raindrop Workshop running on your Mac, fetch what is new:

    uv run Tools/runs.py

The Mac gets the file over Xcode's connection to your iPhone, which has to be unlocked, and hands it to Workshop at `127.0.0.1:5899`. Nothing goes
to Raindrop's own servers. Workshop shows real tasks as `encore.iphone` and scripted tests as `encore.iphone.test`. The length it shows
runs until the Mac fetched the run; `seconds` has the real one. Turning Keep runs off, or erasing the memory, deletes the runs on the
iPhone, not those already in Workshop.

## Install

On a Mac with Xcode 27, from the project folder:

    ./install.sh iphone

`install.sh` in this folder does the work. It asks first and builds afterwards:

1. waits for your iPhone, and says what to do about the cable, Trust and Developer Mode
2. takes the Apple team from Xcode, or opens Xcode so you can sign in. It gives Encore an id of its own for that team, in `Local.xcconfig`
3. gets Rust and XcodeGen into `~/.encore` if they are missing
4. builds the version without Encore's own VPN and installs it
5. opens Clash Mi's page in the App Store, then sends Clash Mi a profile that returns 10.7.0.1 to the phone
6. opens Encore, which does the pairing and asks for the key

Run it again to update, or when a free account's 7 days are over. The team, the id and what Encore saved stay. It never starts an Encore that was
already installed, because that could cut off a task. The build log is `build/install.log`.

Tested with stand-ins for Apple's tools (`tests/test_install.py`), and in parts for real: finding the iPhone and the team, and the unsigned build.
A whole install on a real iPhone, and sending the profile to Clash Mi, haven't been tried.

## Build by hand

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
- `Tools/runs.py`: fetches kept runs for Raindrop Workshop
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
- `ENCORE_SHARE`: share the screen and check that the microphone goes on hearing. You have to allow Apple's panel
- `ENCORE_CHANGE`: with `ENCORE_SCRIPT` or `ENCORE_ASK`, speak up during the task: `seconds|words`, one a line, or `seconds|stop`.
  `seconds|say:words` replays them word by word, as if the microphone had heard them
- `ENCORE_PACE`: time models on a made-up screen, one `model|service tier|reasoning effort` a line. Costs money.
  A fourth part, such as `model|||6000`, times it with a made-up memory of that many characters

Every task also writes how long its parts took to `Library/Application Support/Encore/timings.json`, the last 60 tasks. Only fixed words and
numbers, never what was asked, typed or on screen.

Other switches:

- `ENCORE_PAGE`: open on `settings`, `memory` or `voice`
- `ENCORE_PART`: with `ENCORE_PAGE=settings`, open the `ai` or `names` page
- `ENCORE_INFO`: open the information popovers by themselves
- `ENCORE_KEEP_RUNS`: `on` or `off` sets Settings › Keep runs
- `ENCORE_STILL`: work from screenshots, without the live video
