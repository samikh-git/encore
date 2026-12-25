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
- `guard.py` and `safety.py` check every action and ask you before risky ones
- `memory.py` holds the notes, turns the activity log into text, and runs the reflection
- `learner.py` turns a verified run into a skill with blanks, such as `play {a} in TV`
- `replay.py` runs a skill and checks the result (both only with `exact_replay = true` in `config.toml`)
- `runtime.py` joins these to the live agent

## Safety

- Sending, deleting, buying and similar actions need your OK every time, whatever the notes say. No answer means no.
- Typing into password fields is always refused.
- The agent has no shell access.
- The check works from button names and the app in front. It can miss a risky button that has a harmless name.
- Notes are stored on your Mac in `~/Library/Application Support/Encore/MEMORY.md`, readable only by you.
- To update them, the text of your activity log (requests, steps and replies, no screenshots) goes to the model you chose.
- MiniSkydive's own session history, including screenshots, is stored in `runs/`.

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

## Test

```bash
uv run pytest -q -n 3
uv run python tests/benchmark.py
```

The benchmark uses assumed model delays, so it shows how much waiting is removed, not real speed.
