# Pick mode

Pick mode lets you ask by choosing instead of typing. This page covers how it works, eye movements, the two eye tests and the report.

It is off unless you turn it on in Settings › Control.

## Choosing

Press ⌥P to open it, and Esc to close it. Each screen offers two choices and **Neither**. Press 1 or 2 for a choice and 3 for Neither.

Neither leads to other suggestions, then to apps, then to letters of the alphabet. At the end you get **Do it** and **Back**. Nothing runs before "Do it". Which of two suggestions comes first is left to chance, so the log shows what you prefer and not which place you prefer.

Suggestions come from the model and are weighted by your habits: what you asked before, the app in front, the time of day and what came before.

A request picked this way was worded by Encore, so it is no permission: sending and deleting always [ask first](safety.md).

While Pick mode is on, the name and button names of the app in front, your notes and past requests that fit the moment go to the model you chose. The app and your picks are added to the activity log.

## Eye movements

Turn this on in Settings › Control, after Pick mode. It is off by default.

The two choices lie side by side near the middle, with Neither above. Look **well past** the left or right edge of the screen for a choice, or past the top edge for Neither. It fills up, and a sound says when it is picked. Look back before that to cancel. On the last screen, "Do it" is on the right and "Back" on the left, and "Do it" takes longer.

Why past the edges: a camera can hardly tell two places on the screen apart, but it sees clearly when you look far past an edge. On one person's eyes this was right in all nine tries of a spot test, while a look at the top or bottom was mostly missed. It has been measured on one person only.

- There is no setup, and the keys 1 to 3 always work.
- Encore keeps following where your eyes rest, and each pick you don't take back teaches it how far you look. **Forget my eyes** starts over.
- If you turn your head far, nothing fills.
- The camera is on only while the panel is open.

## The eye reader

Reading eyes needs Google's iris model (Apache 2.0, about 70 MB with its software). Add it with:

```bash
uv sync --project eyes && mkdir -p eyes/models && curl -fLo eyes/models/face_landmarker.task https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/latest/face_landmarker.task
```

Google's software normally reports usage figures to Google and can't be told not to. So Encore runs it as a separate program that macOS gives no network and no way to write files. It refuses to start without the network block, and checks the model file. Pictures of your face never leave the Mac. What Encore learned is a short list of numbers in its settings.

## Dot test

A measurement only. You look at 19 dots for about 40 seconds, and it shows how many centimetres off Encore is when it works out where on the screen you look. Pick mode doesn't use it to pick. The numbers stay in `~/Library/Application Support/Encore/dot-test.json`.

## Spot test

Finds the places Encore tells apart best on your eyes: top, bottom, left and right on the screen, and far up, left and right past its edges. You look at each three times, about 90 seconds in all, and a sound says when to look back. A look at the keyboard is measured too, because it must never count as a choice. Run it again another time to see what still holds after you sit down again. Pick mode was designed from its result: far left, far right and far up came out best. The numbers stay in `~/Library/Application Support/Encore/spot-test.json`.

## Report

This shows how well Pick mode works, and how accurate a headset would have to be:

```bash
uv run python -m encore.pick.report runs/desktop/events.jsonl
```

Settings also shows **Pick results**. The first stage of the [research plan](../RESEARCH.md) is built but not yet judged, and Encore collects nothing for research.
