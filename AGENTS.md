# Encore

Encore is an agent that controls a Mac or an iPhone for its owner: it looks at the screen, listens, clicks and types. It is built on
MiniSkydive. [README.md](README.md) is the overview, and [docs/](docs/README.md) explains each part. Read the page for a part before changing it.
This file has only what the code doesn't tell you.

## Where things are

- `src/encore/`: Encore's own Python (memory, safety, Pick mode). `src/skydive_agent/`: the live agent from MiniSkydive.
- `app/`: the Mac app, in Swift. Its modules are still called `MiniSkydive…`.
- `ios/`: the iPhone app. It runs on the phone alone, without the Mac or the Python. See `ios/README.md`; `ios/PLAN.md` says what is proven.
- `eyes/`: the separate program that reads eye movements. `site/`: the website, with its own `AGENTS.md`.
- `docs/`: the detailed documentation. The README is the short version. `assets/`: the README's header.
- `tests/`: Encore's tests. `base_tests/`: MiniSkydive's.
- `next/`, `runs/`, `app/build/`: ignored by git. They hold backups, private logs and the app in use. Don't clean them up.

## Test

`./dev check` runs what your changes need. It is these lines; run them from the project folder.

```bash
uv run pytest -q -n 3
(cd app && DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --disable-xctest --enable-swift-testing -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks)
ios/Tests/run.sh
(cd site && pnpm check && pnpm build)
```

- A plain `swift test` can succeed without running anything. It only counts if you see "Test run with N tests".
- The Swift window tests open real windows for a few seconds. Add `--skip FloatingWindow` if you didn't touch the windows.
- Swift tests can read the owner's real settings in `~/Library/Application Support`. Code that writes or moves files when it loads must
  not be reachable from a test. This once moved the real API key.
- Every fix gets a new test that fails on the old code and passes on the new.
- A new safety check also needs a test that everyday tasks still finish without a question (`tests/test_decisions.py`).
- Simulated eyes, voices and screens prove little. Say plainly what hasn't been tried by a person or on a real device.

## Build and install

**Mac.** `app/scripts/bundle.sh` replaces `app/build/Encore.app`, which is the app the owner uses. To only check that it builds:

```bash
SKYDIVE_BUNDLE_OUT="$(mktemp -d)" SKYDIVE_SKIP_BRAIN_JSON=1 app/scripts/bundle.sh
```

To install, ask the owner to quit Encore, save the old app as a `.zip`, then build. Never leave a second unzipped `Encore.app` around:
macOS may open that one. The app runs the Python straight from `src/`, so Python edits go live at its next start. Install both together.

Keep the bundle id and the "Skydive-Agent Dev" certificate. With another signature, macOS drops the screen and control permissions.

**iPhone.** Needs Xcode 27 and a phone in Developer Mode.

```bash
cd ios && Tools/prepare.sh free
xcodebuild -project Encore.xcodeproj -scheme Encore -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath build/signed -allowProvisioningUpdates build
xcrun devicectl device install app --device <device> build/signed/Build/Products/Debug-iphoneos/Encore.app
```

- The install sometimes hangs. Stop it and try again.
- Never kill or relaunch Encore on the phone during a task. After a few times iOS stops sharing the screen until a restart.
- Leave time between test runs. A hot phone is slow, so compare speeds only when it is cool.
- The `ENCORE_…` test switches are in `ios/README.md`. Some use the real API key and cost money.

## Change together

- `src/encore/words.py` and `ios/Brain/Words.swift`: run `python3 ios/Tools/words.py`, don't edit the Swift file.
- `src/encore/safety.py` and `ios/Brain/Safety.swift`: the same rules on both.
- `pyproject.toml` and `uv.lock`: run `uv lock`. Use uv, never pip.
- Behaviour and its documentation: `README.md`, the pages in `docs/`, `ios/README.md`, and the site's pages, whose numbers come from the code.
- In files from MiniSkydive or Mobile Dive, the first lines must say that Encore changed them. See `NOTICE`.

## Decisions already made

Don't reopen these unless the owner does.

- **Fast and fluid first**, the iPhone most of all. On harmless steps, act and correct afterwards. This doesn't cover sending, paying or
  deleting.
- **Always interruptible.** The owner can change their mind in the middle of a task, by voice or typing. Nothing may block that.
- **Few questions.** The request is the permission. Ask only about something serious that wasn't asked for, and for paying, deleting for
  good and security settings. If a step is unclear, a second AI check decides, not the owner.
- **Learning is notes.** Encore learns through `MEMORY.md` and a review of its log, not through recorded clicks. When a note is wrong,
  improve the review; don't correct the owner's file by hand.
- **One click.** Anything the app needs is a button in the app, never "run this command".
- **Background work never holds up a task.**
- **Voice stays**, on both apps. On the iPhone it stays on once turned on, and nobody has to say "Encore". Talk back is off by default.
- **Pick mode compares two choices, plus "Neither".** Eyes only, no head movements, no setup step. The choice fills up as confirmation.
  Judge a change on all saved recordings and on resting eyes, not only on the latest test.
- **The iPhone app uses a local VPN** to control its own phone. Clash Mi does that for now; Encore's own VPN comes later.
- **The ChatGPT plan connection is untested.** OpenAI refused it on a free account. Don't debug it or call it working until there is a paid one.

## Design and text

- Swiss Style everywhere: one typeface, a strict grid, lots of space. Use what is in `Design.swift`, `SwissStyle.swift` and `ios/App/Swiss.swift`.
- Red means that Encore is acting or watching. Never use it for decoration, links or errors.
- Settings show one line each. Explanations go behind the small "i".
- Short, plain facts. No slogans or sales talk.

## Working here

- Several agents often work in this folder at once. Run `git status` first. Leave changes you didn't make alone, and stage your own files
  by name, never with `git add -A`.
- Commit, push and install only when the owner asks. For something big, agree on a plan first. If asked for one step, do that step and stop.
- Commit titles are short sentences about what changes for the owner, with "iPhone:" in front for iPhone work.
- Never print, log or commit API keys, screenshots, or the contents of `runs/` and the owner's notes.
