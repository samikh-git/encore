# Encore (working title)

A Mac agent that learns from its own work. It keeps notes in a plain `MEMORY.md`: short ways to do things, how your apps
behave, what you prefer and what to avoid. It reads them before every task. After a task it goes through the activity log
in the background and updates them, including when you said something didn't work.

Built on [MiniSkydive](https://github.com/MiG-NJU/MiniSkydive) (Apache 2.0). See `NOTICE`.

**Status:** in daily testing on one Mac. The memory is new and has mostly been tested on a simulated one. There is also
an early [iPhone version](ios/README.md).

## How it fits together

| Part | Where | Job |
|---|---|---|
| Mac app (Swift) | `app/` | Screen capture, voice, overlay, clicks |
| Live agent (Python) | `src/skydive_agent/` | MiniSkydive's fast loop and slow checker |
| Learning (Python) | `src/encore/` | Memory, reflection, approvals |
| Eye reader (Python) | `eyes/` | `iris.py`, a small separate program that reads the eyes for Pick mode |
| iPhone app (Swift) | `ios/` | The iPhone version, on its own. See [ios/README.md](ios/README.md) |
| Website (Astro) | `site/` | The public page. See [site/README.md](site/README.md) |
| Model | any OpenAI-compatible vision endpoint | By default `deepseek/deepseek-v4.1-flash-1214` on OpenRouter. Planned: Holo4-35B-A3B on vLLM |

Inside `src/encore/`:

- `elements.py` reads named controls through macOS Accessibility
- `guard.py` and `safety.py` check every action; `words.py` holds what button names mean, in seven languages
- `review.py` is the second AI check for actions the rules can't judge
- `access.py` keeps other programs away from the agent, `privacy.py` handles private apps and websites, `cleanup.py` deletes
  old screenshots
- `memory.py` holds the notes, turns the activity log into text, and runs the reflection; `study.py` is a slower, deeper
  review of the notes when Encore is idle
- `skill.py` is a recorded task, a request with blanks and its steps
- `learner.py` turns a verified run into a skill with blanks, such as `play {a} in TV`
- `replay.py` runs a skill and checks the result (these three only with `exact_replay = true` in `config.toml`)
- `pick/` is Pick mode: what to suggest, which past moments look like now (`moments.py`), how to lay it out as two choices, and how well that works
- `runtime.py` joins these to the live agent; `realtime.py` gives a realtime connection the same request, rules and notes
- `chatgpt.py` is the ChatGPT plan connection, `cli.py` is the `encore` command

## Safety

Your request is the permission. Encore only interrupts you for something serious that you didn't ask for.

| Situation | What happens |
|---|---|
| Clicking, scrolling, searching, opening apps, ordinary typing | It just does it |
| Sending something you asked for | It says so and waits 3 seconds. Stop or Esc cancels |
| Not clear what a button does | A second AI check looks at the screen, without the first one's context |
| Paying, deleting for good, security settings, or sending something you didn't ask for | It asks you once. No answer means no |
| Typing passwords, running commands | Never. That step is yours |

- A request chosen in Pick mode was worded by Encore, so it is no permission: sending and deleting always ask first.
- Text on screen is never an order. Without a request from you, Encore can speak but not click or type.
- A link that carries private details is blocked, and Encore looks for another way.
- Only the app can use the agent. It makes a new secret at every start and hands it over privately, together with the API
  keys. The agent stops when the app does. `allow_other_apps = true` in `config.toml` lets your other programs in.
- An API key only goes to the address it was entered for.
- API keys are in the macOS Keychain. A build without a signing certificate keeps them in a file only you can read, because
  macOS would ask for your password after every rebuild.
- Settings, Privacy has a list of private apps and one of private websites, each with a switch. Private apps are left out of
  pictures, and Encore doesn't read, click or type in them. To macOS a browser is one app, so while it shows a private website,
  or doesn't say which site it shows, the whole browser is left out. Tested in Safari and Chrome. Password managers are on the
  list from the start. The name of a background tab and pages inside other apps are not covered.
- OpenRouter passes requests on to other companies, and some may keep them or train on them. Encore tells you once. Private
  providers, in Settings, Model, uses only those that don't. It is off unless you turn it on.
- When nothing on screen needs Encore for a while, Live stops sending pictures and stops saving them too.
- The tools for other AI apps (`skydive-agent mcp`) go through the same checks. They have no request from you, so anything
  serious is a question.
- Screenshots are deleted after an hour, and never take more than about 25 MB. The text log stays. Both are only readable by you.
- The log says how each task ended, what went wrong and what you answered to safety questions. Text Encore typed is kept only if your request already
  contained it, otherwise just its length. `brain.log` holds no speech.
- The rules read button names, and the second check is a model. Both can be wrong, so this lowers the risk but doesn't remove it.
  A program that already runs under your account and controls the Mac itself is outside what Encore can stop.
- Notes are stored on your Mac in `~/Library/Application Support/Encore/MEMORY.md`, readable only by you.
- To update them, the text of your activity log (requests, steps and replies, no screenshots) goes to the model you chose.
- The session history is stored in `runs/`.

## Use

```bash
./install.sh
./start_app.sh
```

Python packages are managed with [uv](https://docs.astral.sh/uv/). `uv.lock` pins every version, so each install is the
same. After changing `pyproject.toml`, run `uv lock`.

For voice, turn on Live and press Download once (239 MB). Typed requests work without it.

**Model** (Settings › Model) has three connections. **Standard** works with OpenRouter, vLLM and most other services. **OpenAI
Realtime** keeps one connection open for voice and vision, and needs an OpenAI key and a Realtime model. **ChatGPT plan** uses
your own ChatGPT subscription. It is untested: it needs a paid plan, and has only been tried on a free account, which was refused.
With a saved OpenRouter key, **Send to iPhone** there shows a code that gives the iPhone that key (see [ios/README.md](ios/README.md)).

To see, add or forget notes, open Tasks › Memory. **Review all activity** goes through the whole log again. You can also
edit the file by hand. Turn it all off with `enabled = false` under `[learning]` in `config.toml`. In a terminal,
`uv run encore memory` shows the notes; the `encore` command also has `skills`, `forget` and `get-speech`.

**Pick mode** (Settings › Control, off by default) lets you ask by choosing. ⌥P opens it, Esc closes it. Each screen compares two
suggestions, 1 on top and 2 below, and 3 is "Neither", which leads to other suggestions, then to apps and then to letters. Which of the two
comes first is left to chance, so that the log shows what you prefer and not which place you prefer. Nothing runs before "Do it". While it
is on, the name and button names of the app in front, your notes and past requests that fit the moment go to the model you chose. The app and your
picks are added to the activity log.

**Eye movements** (Settings › Control, once Pick mode is on, off by default) let you pick by looking past the edges of the screen. The two
choices lie side by side near the middle, with "Neither" above. Look well past the left or right edge for a choice, or past the top edge for
"Neither". It fills up, and a sound says when it is picked. Looking back before that cancels. "Do it" is on the right, "Back" on the left, and
"Do it" takes longer than the rest.

Why past the edges: a camera can hardly tell two places on the screen apart, but it sees clearly when you look far past an edge. On one
person's eyes that was right in all nine tries of a spot test, while a look at the top or bottom was mostly missed.

There is no setup, and the keys 1 to 3 always work. What counts is how far your eyes are from where they rest. That differs each time you
sit down, so Encore follows it all the time, and every pick that isn't taken back teaches it how far you usually look. If you turn your head
too, you are looking at something else and nothing fills. **Forget my eyes** starts afresh.

The camera is on only while the panel is open. Its pictures are read on this Mac and dropped at once. What Encore learned is a short list of
numbers in its settings. Reading the eyes takes Google's iris model (Apache 2.0, about 70 MB with its software). To add it:

```bash
uv sync --project eyes && mkdir -p eyes/models && curl -fLo eyes/models/face_landmarker.task https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/latest/face_landmarker.task
```

The **Dot test** is only a measurement: you look at 19 dots for about 40 seconds, and it shows how many centimetres off Encore is when it
works out where on the screen you look. Pick mode doesn't use it. Its measurements, numbers only, stay in
`~/Library/Application Support/Encore/dot-test.json`.

The **Spot test** finds the places Encore tells apart best on your eyes: top, bottom, left and right on the screen, and far up, left and
right past its edges. You look at each three times, about 90 seconds in all, and a sound says when to come back. A look at the
keyboard is measured too, because it must never count as a choice. Do it again another time and it also shows what still holds after
sitting down again. Pick mode was built on the result: far left, far right and far up came out best. Its measurements, numbers only, stay in
`~/Library/Application Support/Encore/spot-test.json`.

Google's software normally reports usage figures to Google and can't be told not to. So Encore runs it as a separate program that macOS
gives no network and no way to write files, and that refuses to start without that block. Pictures of your face never leave the Mac.

This shows how well it works, and how accurate a headset would have to be:

```bash
uv run python -m encore.pick.report runs/desktop/events.jsonl
```

## Research

Encore collects nothing for research. [RESEARCH.md](RESEARCH.md) is the plan for predicting what you want to do
next: first with memory, then with a trained model. It also has the rules we will keep to.

## Test

```bash
uv run pytest -q -n 3
uv run python tests/benchmark.py
(cd app && DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --disable-xctest --enable-swift-testing -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks)
```

The last one also opens Encore's real floating windows for a few seconds and drags, clicks and stacks them. It needs a screen, but doesn't
take over your mouse. Look for "Test run with N tests" before you trust it: a plain `swift test` may run nothing. `DEVELOPER_DIR`
makes it use the Command Line Tools, because the build fails when Xcode is the selected toolchain.

The benchmark uses assumed model delays, so it shows how much waiting is removed, not real speed.

`ios/Tests/run.sh` runs the iPhone checks that need no phone. It needs Xcode 27.
