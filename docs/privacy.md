# Privacy

This page describes what leaves your Mac or iPhone, what is kept, and what you can turn off.

Encore sends nothing to its authors and tracks no usage.

## What leaves your Mac

It goes to the model service you chose, with your own key.

| What | When |
|---|---|
| Your request, screenshots and the agent's history | While a task runs |
| Screenshots | Also while Live watches the screen |
| Your notes | With every task |
| Activity log text (requests, steps, replies) | Memory reviews after a task |
| Log text, and possibly screenshots | The deeper memory review |
| The name and button names of the app in front, your notes and fitting past requests | While Pick mode is on |
| A screenshot and your request | The second safety check |
| Sound | Only if you choose "Online service" for speech or the OpenAI Realtime connection |

By default, speech is turned into text on your Mac, and only the text is used.

When nothing on screen needs Encore for a while, Live stops sending pictures and stops saving them.

### OpenRouter and private providers

OpenRouter passes requests on to other companies, and some may keep them or train on them. Encore tells you once. **Private providers** in Settings › Model asks OpenRouter to use only companies that say they neither keep nor train on your data. It is off unless you turn it on. Some models then don't work.

## Private apps and websites

Settings › Privacy has a list of private apps and one of private websites, each with a switch. Password managers are on the app list from the start.

- Private apps are left out of pictures, and Encore doesn't read, click or type in them.
- To macOS a browser is one app. While it shows a private website, or doesn't say which site it shows, the whole browser is left out. This was tested in Safari and Chrome.
- The name of a background tab, and pages shown inside other apps, are **not** covered.
- Adding an entry deletes recent screenshots.

## Screenshots

Screenshots are deleted after 60 minutes, and never take more than about 25 MB. Cleanup runs when a screenshot is saved, and every 10 minutes while the agent runs. The text log stays. Both are readable only by you.

## Logs

- The activity log in `runs/` says what you asked, what Encore did, how each task ended, what went wrong and what you answered to safety questions. Text Encore typed is kept only if your request already contained it, otherwise only its length.
- `brain.log` doesn't record the words Encore hears, only how long they were. It does record what Encore says.

## Keys

API keys are kept in the macOS Keychain. A build without a signing certificate keeps them in a file only you can read, because macOS would otherwise ask for your password after every rebuild. A key only goes to the address it was entered for.

## Eye movements

The camera is on only while the Pick panel is open. Its pictures are read on your Mac and dropped at once. See [Pick mode](pick-mode.md#the-eye-reader).

## iPhone

While Encore works, these go to OpenRouter and the company behind the model:

- pictures of the screen, and the words the phone read in them
- what you ask, add or answer, and your notes
- with voice on, the text of what the microphone hears, also during tasks, including talk that wasn't meant for Encore. The usual DeepSeek model decides whether it was meant, even if you chose another model
- names from your list or contacts that sound like what you said
- with learning on, a log of recent tasks
- with an OpenRouter voice, the words Encore speaks, which also go to the company behind the voice

The sound itself stays on the phone, and so does your contact list. Password apps are never pictured or opened. See [iPhone](iphone.md).
