# Memory

Encore keeps notes in a plain text file, `MEMORY.md`, and reads them before every task. This page describes how the notes are written, checked, edited and forgotten.

The memory is new. It has mostly been tested on a simulated Mac.

## The file

It is at `~/Library/Application Support/Encore/MEMORY.md`, readable only by you. It has these sections:

| Section | Holds |
|---|---|
| From you | What you told Encore to remember. Encore never changes this section |
| How to | Short ways to do things |
| Apps | How your apps behave |
| Preferences | What you prefer |
| Avoid | What didn't work |

The file holds up to 120 notes of up to 240 characters. About 8000 characters of notes go to the model. If there are more, your own notes come first, then notes that share words with the request.

## Review after a task

About 20 seconds after a task, a model reads the new part of the activity log, with a few earlier tasks for context. It runs in the background. It answers with single changes: add, replace or remove a note. It can also record a hunch, an idea it isn't sure of yet. It includes tasks where you said something didn't work. Reviews it missed are made up when the app connects.

The program refuses a note that:

- is too short or too long
- holds screen positions
- holds something that looks like a password, a key or a long number
- tells the agent to skip your approval
- holds an email address or an unsafe link, or a link to a site that was never opened or named

It also refuses any change under "From you". This is in `src/encore/memory.py`.

## Deeper review

A slower review (`src/encore/study.py`) checks the notes against many tasks. It runs after Encore has been idle for 5 minutes, when at least 10 tasks are new, at most 3 times in 24 hours.

- It sees an overview of up to 80 recent tasks, can search older ones, and can open screenshots that still exist.
- A new or changed note needs at least two tasks behind it, or your own exact words.
- A separate model call checks each such note. No answer counts as no.
- One review can remove only a limited number of notes: 3, or a quarter of them if that is more.
- It also rechecks up to 10 older notes that were never proven, and undoes those that turn out wrong.
- A new request stops it.

**Review all activity** in Tasks › Memory starts this review now, without waiting.

## What is never kept

- Passwords, keys and long numbers are refused as notes.
- Text Encore typed is kept in the log only if your request already contained it. Otherwise only its length is kept.
- The iPhone has its own, separate notes, see [iPhone](iphone.md).

The refusals are pattern checks in code and instructions to a model. They lower the risk and can't rule it out.

## See, edit and forget

Open **Tasks › Memory**. There you can:

- see each note and the request it came from
- press **Forget** on a note
- type something under "Tell Encore something to remember", which goes to "From you"
- press **Open MEMORY.md** to edit the file by hand

In a terminal:

```bash
uv run encore memory      # show the notes
uv run encore skills      # list recorded tasks
uv run encore forget <id> # forget a recorded task
```

The command also has `get-speech`. It reads a `config.toml` only if you pass `--config`.

To turn memory off, set this in `config.toml`. Notes then also stop going to the model.

```toml
[learning]
enabled = false
```

## Exact replay (off by default)

This is the older way of learning. Set `exact_replay = true` under `[learning]` to use it.

- After a run that the slow checker confirmed, `learner.py` saves it as a **skill**: a request with blanks, such as `play {a} in TV`, and its steps.
- `replay.py` runs the steps without asking the model each time. It finds controls by name and checks the result.
- If the screen differs from what was recorded, it hands over to the model.
- After two failures in a row, a skill pauses.
- Sending, paying and deleting still go through the [safety checks](safety.md).

It is off because recorded clicks could learn mistakes.
