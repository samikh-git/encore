<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/header-dark.svg">
  <img src="assets/header-light.svg" width="100%" alt="Encore. An agent for Mac and iOS.">
</picture>

<br>

[![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-777777?style=flat-square&labelColor=555555)](docs/getting-started.md)
[![iOS 27](https://img.shields.io/badge/iOS-27-777777?style=flat-square&labelColor=555555)](docs/iphone.md)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-777777?style=flat-square&labelColor=555555)](LICENSE)

**[Get started](#get-started-on-a-mac)** &nbsp; **[How it works](#how-it-works)** &nbsp; **[Safety](#safety-and-privacy)** &nbsp; **[Docs](docs/README.md)**

Encore is an open-source agent for Mac and iPhone. You say or type what you want, and it does it on your screen: it looks, clicks, scrolls
and types in the apps you already have. It keeps notes on what worked, so it knows your apps and habits better over time.

> [!NOTE]
> Encore is a working title and an early version, in daily testing on one Mac and one iPhone. It is built on
> [MiniSkydive](https://github.com/MiG-NJU/MiniSkydive).

## Get started on a Mac

You need macOS 14 or later and an API key for a model that can read images. An [OpenRouter](https://openrouter.ai) key works with the
settings Encore comes with. The installer gets what else is missing.

1. In the project folder, install and open Encore:

   ```bash
   ./install.sh
   ./start_app.sh
   ```

2. Allow Screen Recording and Accessibility when macOS asks, then reopen Encore. It needs them to see the screen and to click.
3. Open Settings › Model, paste your key and press Save.
4. Type a request in the bar, such as "Open Calculator and work out 12 times 7", and press Run.

Press Esc or Stop to stop it at any time. To talk instead of typing, turn on Live and download the speech model once (239 MB). While Live
is on, Encore also sends pictures of your screen between requests.

Stuck? `./start_app.sh doctor` checks the setup, and [Getting started](docs/getting-started.md) has more help.

**On an iPhone:** with iOS 27 on the phone and Xcode 27 on your Mac, `./install.sh iphone` builds the app and puts it on your phone. This
installer is new and hasn't been tried from start to finish on a real iPhone. See [Encore on iPhone](docs/iphone.md).

## How it works

1. **It looks.** Encore takes a picture of the screen, and on the Mac also reads the names of the buttons in it.
2. **It acts.** The picture, your request and Encore's notes go to an AI model of your choice. The model answers with steps, and Encore
   carries out each one as it arrives instead of waiting for the whole answer.
3. **It checks.** Every step passes the safety rules first. On the Mac, a slower look afterwards decides whether the task is done or
   needs more work.
4. **It learns.** After a task, Encore goes through its log in the background and updates `MEMORY.md`, a plain text file you can read and
   edit. It reads those notes before the next task.

On the Mac, a Swift app handles the screen, your voice and the clicks, and starts a Python program that talks to the model. The iPhone app
does all of this by itself, without a Mac. [Architecture](docs/architecture.md) explains the parts.

You can also ask without typing or talking. In **Pick mode**, Encore suggests two things at a time and you choose one, with a key or, if you
turn it on, with your eyes. Eye picking needs [Google's iris model](docs/pick-mode.md#the-eye-reader), a separate download. See
[Pick mode](docs/pick-mode.md).

## Safety and privacy

Your request is the permission, so Encore rarely interrupts you.

- It asks first before paying, deleting for good, or sending something you didn't ask for.
- When you did ask it to send something, it says so and waits 3 seconds, so you can stop it.
- On the Mac, it never types into a password field or a terminal. Those steps are yours.
- When it can't tell what a button does, a second AI check looks. Security settings get that check or a question to you.

Pictures of your screen go to the model provider you choose. Nothing goes to us, and there is no usage tracking. On the Mac, you can mark
apps and websites as private, and then Encore leaves them out of its pictures.

> [!IMPORTANT]
> The rules and the AI can both be wrong, so this lowers the risk but doesn't remove it. Read [Safety](docs/safety.md) and
> [Privacy](docs/privacy.md) before you use Encore for anything important.

## Learn more

| Page | What it covers |
|---|---|
| [Getting started](docs/getting-started.md) | Setup, permissions and common problems |
| [Architecture](docs/architecture.md) | The parts, and what happens during a task |
| [Models](docs/models.md) | Connections, providers and settings |
| [Memory](docs/memory.md) | What Encore notes down, and how to change it |
| [Safety](docs/safety.md) and [Privacy](docs/privacy.md) | The rules, and what leaves your devices |
| [Pick mode](docs/pick-mode.md) | Choosing instead of asking, also with your eyes |
| [Encore on iPhone](docs/iphone.md) | The iPhone app, and how to build it |
| [Development](docs/development.md) | Folders, tests and builds |
| [Research](RESEARCH.md) | A plan for predicting what you want to do next |

If you change the code, start with [Development](docs/development.md). [AGENTS.md](AGENTS.md) has the short version for coding agents.

## License

Apache 2.0, see [LICENSE](LICENSE). [NOTICE](NOTICE) lists the projects Encore builds on.
