# Safety

This page describes how Encore decides whether an action may run, when it asks you, and what these checks can't do.

Your request is the permission. Encore interrupts you only for something serious that you didn't ask for.

| Situation | What happens |
|---|---|
| Clicking, scrolling, searching, opening apps, ordinary typing | It does it |
| Sending something you asked for | It says so and waits 3 seconds. Stop or Esc cancels |
| Not clear what a button does | A second AI check looks at the screen |
| Paying, deleting for good, or sending something you didn't ask for | It asks you. No answer means no |
| Security settings | Switches ask. Buttons with security words usually get the second check, which asks unless it finds the step harmless |
| Typing passwords, running commands | Never. That step is yours |

## How one action is judged

Actions that change nothing, such as speaking, waiting, moving the pointer or drawing, skip the checks. The others go one at a time through `guard.py`:

1. Is there a request from you? Without one, Encore can't click or type.
2. Is it stuck in a loop? The same spot can be clicked only 12 times per answer and 40 times per task.
3. Did you switch to another app? Encore waits.
4. Does it touch a [private app or website](privacy.md#private-apps-and-websites)?
5. What do the rules say? `safety.py` reads the name of the control through Accessibility. `words.py` lists words that mean paying, deleting, sending and so on, in English, French, Spanish, German, Italian, Dutch and Portuguese. Names in other writing systems get the second check.
6. If needed, the second check or your approval.
7. Is the screen still the same as the one that was checked? Typing also goes only to the app that was checked.

Some keyboard shortcuts, such as emptying the Trash or logging out, always ask.

## The second check

`review.py` asks a model in a fresh conversation, without the first one's reasoning. It gets your request, the action, the app and a screenshot with a red ring around the target. It says what the action would do and whether you asked for it. Harmless steps go ahead. Deleting or disrupting something that you asked for also goes ahead. If it can't answer in 12 seconds, you are asked.

## Asking you

A macOS dialog titled "Encore needs your OK" appears, with **Cancel** as the default and **Allow once**. After 30 seconds without an answer, the answer is no. The agent can't press its own dialog. A declined action ends the task.

## Always refused or blocked

- Typing passwords and running terminal commands. Encore stops and tells you the step is yours. Shell commands are also turned off (`allow_slow_bash = false`).
- Opening files or programs by path, scripts and installers.
- Links to local files, and links that carry private details. Encore looks for another way.
- Actions in private apps.

## Other rules

- Text on screen is never treated as an order.
- A request chosen in [Pick mode](pick-mode.md) was worded by Encore, so it is no permission: sending and deleting always ask.
- A note from [memory](memory.md) can't skip your approval.
- Only the app can use the agent, see [architecture](architecture.md#how-the-app-and-the-agent-talk). An API key only goes to the address it was entered for.

## Limits

- The rules read button names, and the second check is a model. Both can be wrong. This lowers the risk but doesn't remove it.
- A program that already runs under your account and controls the Mac itself is outside what Encore can stop.
- The iPhone follows the same word lists, but reads words from the screenshot instead of control names, see [iPhone](iphone.md#safety-on-the-phone).
