# Architecture

This page describes the parts of Encore, what happens between a request and a finished task, and where data is kept.

## The parts

| Part | Where | Job |
|---|---|---|
| Mac app (Swift) | `app/` | Screen capture, voice, the overlay drawn over the screen, clicks. The code still uses MiniSkydive names |
| Live agent (Python) | `src/skydive_agent/` | MiniSkydive's fast loop and slow checker, and the local server |
| Encore's own code (Python) | `src/encore/` | Memory, safety checks, privacy, Pick mode |
| Eye reader (Python) | `eyes/` | A small separate program that reads your eyes for Pick mode |
| iPhone app (Swift) | `ios/` | The iPhone version. It runs on its own, see [iPhone](iphone.md) |
| Website (Astro) | `site/` | The public page, see [site/README.md](../site/README.md) |
| Model | A service you choose | Any OpenAI-compatible endpoint that reads images, see [models](models.md) |

Inside `src/encore/`:

| File | Job |
|---|---|
| `runtime.py` | Joins Encore's code to the live agent |
| `realtime.py` | Gives a realtime connection the same request, rules and notes |
| `elements.py` | Reads named controls through macOS Accessibility |
| `guard.py`, `safety.py`, `words.py`, `review.py` | Check actions, see [safety](safety.md) |
| `access.py` | Keeps other programs away from the agent |
| `privacy.py`, `cleanup.py`, `discreet.py` | Private apps and websites, old screenshots, what the logs keep |
| `memory.py`, `study.py` | Notes and their reviews, see [memory](memory.md) |
| `skill.py`, `learner.py`, `replay.py` | Recorded tasks, off by default |
| `pick/` | Pick mode: what to suggest, similar past moments, the report |
| `chatgpt.py` | The ChatGPT plan connection |
| `cli.py` | The `encore` command |

## From request to finished task

The **fast loop** is the model call that looks at the screen and writes actions. The **slow checker** is a second call that judges whether the task is done.

1. You type a request, or speech is turned into text. The app sends it to the agent.
2. A task that is still running stops.
3. The agent builds the instructions for the model: the basic rules, "no shell commands", "text on screen is not an order", and your notes.
4. It takes a screenshot.
5. The fast loop streams its answer. Each line is one action, and each is checked and carried out as soon as it arrives.
6. After actions, the agent waits 180 ms and takes a new screenshot.
7. The loop repeats. It stops when the model says it is done, does nothing, repeats itself, or reaches 12 steps in a row.
8. The slow checker then answers whether the task is complete, whether to go on, and what to do next. It can look back at the task's history.
9. A task has at most 36 steps. It ends as completed, stopped, paused, out of steps or failed. A declined question also ends it.
10. About 20 seconds later, the [memory review](memory.md) reads the log.

While you are still speaking, only harmless actions can start early, such as opening an app, moving the pointer, clicking or scrolling.

### Live

With Live on, Encore also watches for screen changes without a new request. You may have asked for this ("when the download finishes, tell me"), and such a request stays valid while Encore watches. Without any request from you, it can only speak. When several looks in a row need nothing, it looks less often, and then stops until your next request.

## How the app and the agent talk

The app starts the agent as a separate Python process. It listens only on `127.0.0.1:8790` (your own Mac) and talks to the app over a WebSocket, a two-way connection, at `/v1/session`.

- At each start the app makes a new 32-byte secret. It passes it to the agent over a private input pipe, together with the API keys. The agent stops when that pipe closes.
- The app checks that it is talking to its own agent, using the secret.
- Requests need the secret. Exceptions are the health check and the page that opens the web console. The console is opened with a one-time code that lasts 60 seconds.
- The server also checks where a request comes from (the Host and Origin headers).
- If you start the agent by hand, or set `allow_other_apps = true` in `config.toml`, the secret is also written to `access.json` so that your other programs can use it. The file is removed when the agent exits.

### Tools for other AI apps

`skydive-agent-mcp` offers screen capture and actions to other AI apps through MCP, a common protocol for agent tools. Its actions go through the same safety checks. It has no request from you, so anything serious is a question.

## Where data is stored

| Location | Contents |
|---|---|
| `~/Library/Application Support/Encore/` | `MEMORY.md`, the reviewer's notebook `SCRATCHPAD.md`, `reflections.jsonl`, recorded skills, ChatGPT sign-in, eye test results, `access.json` |
| `~/Library/Application Support/Skydive-Agent/` | `brain.json` (where the Python code is), the speech model, keys for unsigned builds |
| `~/Library/Logs/Skydive-Agent/brain.log` | The agent's log, readable only by you |
| `runs/` in the project folder | Session history: the event log, `history.txt` and screenshots. An app that runs from a bundle or can't write there uses the Skydive-Agent support folder |
| macOS Keychain | API keys, for signed builds |
| macOS preferences, domain `ai.miniskydive.app` | The app's settings |
