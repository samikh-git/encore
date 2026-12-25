# Encore (working title)

A Mac agent that learns from its own work. It keeps notes in a plain `MEMORY.md`: short ways to do things, how your apps
behave, what you prefer and what to avoid. It reads them before every task. After a task it goes through the activity log
in the background and updates them, including when you said something didn't work.

Built on [MiniSkydive](https://github.com/MiG-NJU/MiniSkydive) (Apache 2.0). See `NOTICE`.

**Status:** in daily testing on one Mac. The memory is new and has mostly been tested on a simulated one.

## How it fits together

| Part | Where | Job |
|---|---|---|
| Mac app (Swift) | `app/` | Screen capture, voice, overlay, clicks |
| Live agent (Python) | `src/skydive_agent/` | MiniSkydive's fast loop and slow checker |
| Learning (Python) | `src/encore/` | Memory, reflection, approvals |
| Model | any OpenAI-compatible vision endpoint | Planned: Holo4-35B-A3B on vLLM |

Inside `src/encore/`:

- `elements.py` reads named controls through macOS Accessibility
- `guard.py` and `safety.py` check every action; `words.py` holds what button names mean, in seven languages
- `review.py` is the second AI check for actions the rules can't judge
- `access.py` keeps other programs away from the agent, `cleanup.py` deletes old screenshots
- `memory.py` holds the notes, turns the activity log into text, and runs the reflection
- `learner.py` turns a verified run into a skill with blanks, such as `play {a} in TV`
- `replay.py` runs a skill and checks the result (both only with `exact_replay = true` in `config.toml`)
- `pick/` is Pick mode: what to suggest, which past moments look like now (`moments.py`), how to lay it out on four places, and how well that works
- `runtime.py` joins these to the live agent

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
- The tools for other AI apps (`skydive-agent mcp`) go through the same checks. They have no request from you, so anything
  serious is a question.
- Screenshots are deleted after an hour, and never take more than about 25 MB. The text log stays. Both are only readable by you.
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

To see, add or forget notes, open Tasks › Memory. **Review all activity** goes through the whole log again. You can also
edit the file by hand. Turn it all off with `enabled = false` under `[learning]` in `config.toml`.

**Pick mode** (Settings › Control, off by default) lets you ask with the keys 1 to 4. ⌥P opens it, Esc closes it. Three places
hold suggestions, the fourth is "None of these", which leads to apps and then to letters. Nothing runs before "Do it". While it
is on, the name and button names of the app in front, your notes and past requests that fit the moment go to the model you chose. The app and your
picks are added to the activity log. This shows how well it works, and how accurate a headset would have to be:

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
```

The benchmark uses assumed model delays, so it shows how much waiting is removed, not real speed.
