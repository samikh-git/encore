# Getting started

This page takes you from a fresh copy of the project to your first request. It also lists common problems.

## Requirements

- A Mac. It needs macOS 14 or later. Encore has been tested daily on one Mac only.
- Apple's command line tools, which include the Swift compiler. If they are missing, the installer opens Apple's installer and waits for it.
- [uv](https://docs.astral.sh/uv/), which gets Python and the packages. If it is missing, the installer puts a copy in `~/.encore/bin`.
- A model that can read images, and a key for it. The default is a model on [OpenRouter](https://openrouter.ai), a service that passes your requests to AI companies.

## Install and start

```bash
./install.sh
./start_app.sh
```

`install.sh` installs the exact package versions in `uv.lock`, checks the local voice detector, and builds the app into `app/build/Encore.app`. If Encore is open, it asks you to quit it first. Run it without `sudo`. For the iPhone app, use `./install.sh iphone`, see [iPhone](iphone.md#install).

If a code signing certificate named `Skydive-Agent Dev` is in your keychain, the build signs with it. Otherwise the build is signed ad hoc, which means without a certificate. See [privacy](privacy.md#keys) for what that changes.

| Command | What it does |
|---|---|
| `./start_app.sh` | Builds the app if it is missing, quits a running copy and opens it |
| `./start_app.sh stop` | Stops Encore. `stop --all` also closes an SSH tunnel |
| `./start_app.sh doctor` | Checks the services and prints the model, speech settings and macOS permissions |
| `./start_app.sh brain` | Runs only the agent, in the terminal. Its access secret is then written to a file, see [architecture](architecture.md#how-the-app-and-the-agent-talk) |
| `./start_app.sh tunnel` | Opens an SSH tunnel to your own model server, set with `REMOTE_SSH_TARGET` |

The script reads `.env.local` in the project folder if you create one.

## Give macOS permissions

Encore asks for these. You can see them in Settings › Permissions.

| Permission | Needed for |
|---|---|
| Screen Recording | Seeing the screen |
| Accessibility | Clicking and typing, and reading the names of controls |
| Microphone | Live, the voice mode |
| Camera | Eye movements in [Pick mode](pick-mode.md) only |

Without Screen Recording and Accessibility, a request stays in the text field. If a permission doesn't work although it looks granted, follow "Not working?" in Settings: remove Encore from the list, add it again, then reopen Encore.

## Choose a model and enter a key

Open Settings › Model. For the default setup, keep the **Standard** connection and the address `https://openrouter.ai/api/v1`, and paste your OpenRouter key. A new address needs its own key. Other choices are described in [models](models.md).

## Download the voice model

Typed requests work without this. To speak to Encore, turn on Live and press **Download** once, or use Settings › Voice. The download is 239 MB, from Hugging Face. Speech is then turned into text on your Mac.

## Make your first request

1. Press ⌥Space to show the bar.
2. Type a request, such as `turn on dark mode`, and press Return.
3. Watch it work. Press Esc to stop the task.

| Shortcut | Action |
|---|---|
| ⌥Space | Show or hide Encore |
| ⌃Space | Turn Live on or off |
| ⌥D | Draw on the screen |
| ⌥P | Open Pick mode, when it is on |
| Esc | Stop the task, clear drawings and captions, or close Pick mode |
| Esc twice, quickly | Stop everything and turn Live off |

You can also use the menu bar icon or the Dock icon.

## Stop or quit Encore

Esc stops the current task. **Stop** in Tasks › Recent does too. To quit, use the app's menu or `./start_app.sh stop`. The agent stops when the app does.

## Common problems

Run `./start_app.sh doctor` first. Its first check looks for a model server at `http://127.0.0.1:8002/v1` unless you set `SKYDIVE_API_BASE_URL`. So it can warn "LLM endpoint NOT reachable" although your model in `config.toml` or Settings is fine. The later `Config LLM` line shows the model from `config.toml`, not what you saved in the app.

The agent's log is `~/Library/Logs/Skydive-Agent/brain.log`.

| Message or symptom | What to do |
|---|---|
| "Another program is using Encore's connection..." | Something else uses port 8790. Close it, or an older copy of Encore |
| "Encore can't find the part that does the work..." | Run `./install.sh` again |
| A permission is granted but nothing happens | Remove it and add it again, then reopen Encore |
| Voice does nothing | Download the speech model, and check the Microphone permission |
| "No private provider offers this model" | Choose another model, or turn off Private providers |
