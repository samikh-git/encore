# Encore for iPhone: plan for the VPN version

Status: steps 1 to 3 done. Step 4 (Encore's own VPN) waits; Clash Mi is used meanwhile. Step 12 (sharing) waits for it. Steps 5 to 10 are
built in part or in full, and none has fully passed its "Done when" test yet. Step 11 (change your mind in the middle) is built,
but no spoken interruption inside a running task has been recorded yet. Written 25 December 2026, updated 27 December.

**Goal:** Encore runs on the iPhone alone. You ask for something, it sees the screen, taps and types
in other apps, and gets faster at things it has done before.

**How it works:** Encore pairs with its own phone. A small VPN on the phone sends Encore's requests
back to the phone, where Apple's developer controls carry them out. The VPN carries no other traffic.

## Where we are

| Part | State |
|---|---|
| Pairing, connecting, opening an app, tapping | Works on an iPhone 16 Pro, iOS 27.2.1, through Clash Mi: 10 of 10 runs |
| Encore's own VPN (`Route`) | Builds in Xcode 27.3, never run on an iPhone |
| Library that talks to Apple's controls (`Native`) | Connecting, tapping, typing and live video work on the iPhone. Installing the control files hasn't run there |
| Calculator test | Passed on the iPhone, 10 of 10 (step 3) |
| Screenshot, scroll, Home, opening apps, long press | Work on the iPhone |
| Typing and pasting | Typing works in Settings' search. Pasting not seen yet |
| Live screen video, also behind other apps | Works on the iPhone. It replaced pausing for screenshots |
| Assistant loop, safety checks, second AI check | Work on the iPhone with the real AI. One run each: a multiplication in Calculator 13.5 s (was 27.3), a Bluetooth search in Settings 13.1 s (was 18.9) |
| Opening an app without the AI | Works on the iPhone: 0.1 to 0.3 s once connected. Connecting takes about 1.7 s when Encore has just started |
| Calculator task, 12 times 7 | One run: 8.1 s, of which 1.8 s connecting (was 13.5) |
| Dynamic Island: progress, questions | Works on the iPhone. Its buttons haven't been pressed yet |
| Installing Apple's control files from the phone | Connected and tested on the Mac, never run on an iPhone |
| Voice and talk back | Built. Names work in real use; several cases not checked (step 8) |
| Learning | Plain notes and the review after a task are built. A faster repeat is not shown (step 9) |
| Runs in Raindrop Workshop | Works: one real task fetched from the iPhone with its steps. By hand, `uv run Tools/runs.py`. The Mac agent isn't connected |
| Key from the Mac | A made-up key arrived. Camera scan and real key not checked (step 7) |

## Decisions

1. **VPN: settled for now.** We tried the free route first (a free account and the Clash Mi VPN app), and it
   worked: 10 of 10 runs. Encore keeps using Clash Mi, and its own VPN comes later. Still open: when to pay
   Apple's $99 membership, which Encore's own VPN needs.
2. **Who can use it.** Steps 1 to 11 assume only you. After that a small group you approve, through AppDrop (step 12). Not the App
   Store or public TestFlight: Apple's rules allow only public APIs used as intended, and VPN apps only from organizations.

## Step 1. Get ready

Done.

You:
- Tell me the iPhone model and iOS version. This version needs iOS 27.
- Update macOS to 26.6 or later, then install Xcode 27.
- Turn on Developer Mode on the iPhone.
- Sign in to Xcode with your Apple account.
- Free route only: install Clash Mi.

Me, after you approve the download: fetch Rust 1.95.0, its iPhone target and the library's packages.

**Done when:** Xcode sees the iPhone.

## Step 2. Build it

- Done: compile the library and the app, and fix what only Xcode can find.
- Done: before the first tap, connect the control-file install, so a missing file is not mistaken for a
  failed test. It downloads files from a community mirror, checks them, and sends device details to
  Apple for authorization. The app says so before it starts.
- Done: set the position of Calculator's 5 key from a real screenshot, in Scientific mode.

**Done when:** Encore opens on the iPhone. Met.

## Step 3. Prove one tap

Unplugged from the Mac: pair, tap Encore's own square, open Calculator, press 5. Repeat 10 times.

**Done when:** at least 9 of 10 runs press 5, and none taps in the wrong app. Met: 10 of 10 through Clash Mi.

This was the point to stop if it had failed: the fallback was a test-app version, which needs no VPN.

## Step 4. Switch to Encore's own VPN

Not started on the iPhone; Encore uses Clash Mi for now. Later you join Apple's developer program, and I
build with `Tools/prepare.sh` instead of `Tools/prepare.sh free`.

Build the VPN as its own Swift package that any app can use, not only Encore:

- Start as a package folder inside Encore: the packet rules, the VPN extension's code and the controller
  that starts and stops it. Pairing, tapping and the AI stay in Encore.
- Give it its own error messages, and let each app set the VPN's name, address and ports.
- Keep the strict rules as the default, so only the connections Apple's controls need get through.
  General loopback is something an app turns on.
- Once it passes on the iPhone, move it to its own public repo with a small example app. Encore then
  uses it like any other app.
- Keep the Apache-2.0 licence and the credit to Mobile Dive, which the code is adapted from.
- Say in its README that each app still needs its own small VPN extension and Apple's paid membership.
- Choose a name that isn't tied to Encore, and check that it is free. Ask before publishing.

**Done when:** step 3 passes again with Clash Mi removed and Encore using the package. Publishing the
repo comes after that.

## Step 5. Make it dependable

- Done: keep one connection open for a whole session. Measured on 26 December: 21 of 21 taps on one connection
  landed in about 50 ms, but after quick reconnections the first tap took up to 3 seconds. Always feel a
  tap in Encore itself before the first one in another app, so a late tap can't land in the wrong place.
- Recover when iOS stops saying which app is in front. Seen on 26 December after Encore was closed in the
  middle of tasks several times: iOS's accessibility helper no longer answered any new connection, and waiting
  didn't help. Restarting the iPhone fixed it. Likely cause, not proven: sessions that were never closed. Encore now stops with a clear message.
- After a phone restart: reconnect and reload the control files without the Mac. Built, but never run on the
  iPhone. Clash Mi stays off after a restart until you turn it on again.
- On cellular alone: guide you through the short Airplane Mode step. The connection then stays open. The
  message is written; not tried.
- With another VPN on: say so clearly. iOS normally runs one at a time. The messages are written; not tried.
- A Stop control that works from any app, and an automatic stop when the phone locks. Built: Stop in the
  Dynamic Island (not pressed yet), saying "stop" (not checked from another app), and the stop on lock (not
  checked).

**Done when:** each case either recovers or says exactly what to do. Not met: most cases are untried.

## Step 6. See and act

- Done: watch the screen as live video, and send only the pictures the AI needs. The video comes from Apple's
  developer controls, not from screen sharing. It works behind other apps and replaced pausing for a
  screenshot. Each step is carried out while the AI is still writing the next one. A picture is judged by the
  time the video gives it, because a slow reader once got pictures 6 seconds old and tapped on the past.
- Done: swipe, type, paste and Home are connected. Pasting hasn't been seen working.
- Done: before each action, check that the expected app is still in front.
- Settled: iOS's on-screen item list is too slow for this, so the phone reads the words in the picture.

**Done when:** a fixed script, without AI, opens Notes and types a line correctly. Not confirmed: no run of
this Notes test is recorded.

Found on 26 December: iOS opens its own panel over the top of the next app while Encore works, and keeps it
open. Encore closes it with a flick. The first tap on the Home Screen's Search after that flick gets lost.

The first real request missed keys, because the AI judges positions poorly. It now gets the words the phone
reads with their positions, and a near miss is moved onto the named button. A second reading of each picture
finds single digits the first one misses, and one answer can hold up to 12 taps. All of it worked on
the iPhone. A lone x or o is ignored, because it is nearly always part of an icon.

## Step 7. Add the AI, with safety checks first

All of the list below is built.

- Rewrite the Mac agent's main loop in Swift. The Mac version is Python and stays unchanged.
- Move the safety checks first, with the Mac's rules: the request is the permission. Only something serious
  that wasn't asked for, paying, deleting for good and security changes ask. No answer always means no.
- iOS doesn't give button names fast enough, so the phone reads the words in the screenshot. A step it is
  unsure about gets a second AI check, not a question.
- Keep the OpenRouter key in the iPhone's Keychain. You enter it yourself.
- Tell you plainly that pictures of your screen go to the AI provider.

**Done when:** five everyday tasks work without a question, and every risky test action is held back. Not met:
there is evidence for only two or three tasks, such as the sum and the search above. The safety rules have
checks that need no phone (`Tests/run.sh`); risky actions haven't all been tried on the iPhone.

### Then: get the key from the Mac

Built on 26 December. A made-up key arrived on the iPhone in half a second, a used code was refused, and a key OpenRouter
rejects was reported on both sides. Still to do: scan with the camera and move the real key. The Paste button stays as the
simple route. The shared code is `app/Sources/MiniSkydiveKit/Core/KeyTransfer.swift`.

- Mac: **Settings › Model › Send to iPhone** shows a QR code. iPhone: **Get key from Mac**, on the key screen
  or in **Settings › AI**, scans it, checks the key with OpenRouter and saves it in the Keychain. The model and
  the private providers setting come along.
- The QR code never holds the key, only a one-time secret and how to reach the Mac. The key travels over the
  same Wi-Fi, encrypted and authenticated with that secret. No server of ours, no iCloud.
- The code works once and expires after about 2 minutes. The Mac says when the iPhone has the key.
- With the Mac's firewall on, macOS asks once whether Encore may accept incoming connections.
- Never log the key or the secret. Test with a made-up key; you move the real one.
- Done: a camera explanation, and a corrected local network text.
- API keys only. A ChatGPT sign-in is not copied: sharing one between devices can sign one of them out.

**Done when:** a made-up key arrives, a used or expired code is refused, and the real key works after you send it.
Partly met: the real key is still to do, and an expired code isn't recorded as tried.

## Step 8. Voice

Built. Talk to Encore and hear short replies. Listening is off until you tap **Talk**. From then on it stays
on, in other apps too and the next time Encore opens, until you turn it off. There is no wake word. Talk back is
off unless you turn it on, and uses the iPhone's own voice or any speech model at OpenRouter.

Tested on the iPhone on 26 December:

- An AI check decides whether something was meant for Encore: 14 of 14 right in a test, about 0.45 s each.
- Names are heard by two speech readers. 6 of 7 were found with a synthetic voice, and you confirmed that
  names work in real use.
- Eight speech models were timed without playing sound, one try each. The fastest started after 0.3 s
  (ElevenLabs v4 Turbo).

Not checked: battery use of always-on listening, whether listening resumes after a phone call, and whether Encore
reacts to its own voice through a real speaker.

**Done when:** you can start, correct and stop a task by voice from another app. Not confirmed: stopping and
correcting from another app haven't been checked.

## Step 9. Learning and speed

- Done: move over the memory notes and the review that runs after a task, in parallel, never blocking the next one.
- Dropped: replaying recorded steps without the AI. Recorded clicks learned mistakes and nothing from your
  corrections. Instead, when a note gives the steps, the AI is told to write them all in one answer.
- Done: keep iPhone notes separate from Mac notes, because the steps differ.

**Done when:** a repeated task is measurably faster the second time, and still correct after an app's
layout changes. Not met: neither is shown yet, and the notes may not always be reliable.

## Step 10. Finish the design

Apply the Mac app's Swiss design to the real screens: ask, working, needs your OK, done, problem,
memory, settings. Setup is done with buttons, never Terminal.

The screens are built in this design.

**Done when:** a fresh install can be set up without reading instructions elsewhere. Not tested.

## Step 11. Change your mind in the middle

Built on 26 December 2026. Works on the iPhone with scripted changes: "no, open Calculator" was open 0.9 s later and the waiting tap never
happened, and "no, do not send it" stopped a made-up send. **Not proven yet: the same by voice, with another app in front.** Encore's
microphone did get sound in every second while the screen was shared, but no recognised words were logged.

27 December, from the owner's own test: speech is recognised with another app in front while the screen is shared (several requests in Music).
But none of the nine spoken tasks recorded an interruption. A correction came after the task had ended, so it took the slow way of a new
request, and until someone had finished speaking Encore went on tapping. Now:

- From the first word on, Encore touches nothing until it is clear what was said (6 s at most, and not again for 30 s after talk nearby).
- "No, open Calculator" opens it without the AI, which then goes on from there. A correction within 15 s after a task needs no check either.
- A full stop left over from the sentence before no longer counts as someone talking.
- The timings show when someone began to speak, how long Encore kept still, and what was heard but not meant for it.

Tested on the iPhone with words replayed one by one (`say:`), not with a voice. Memory: 2,000 characters made no difference to the first
word of an answer (0.59 s against 0.58 s without), 6,000, which is the most it sends, perhaps 0.1 s. Seven answers each.

What changed against the plan below: the microphone and a live picture do work together, with Apple's screen sharing instead of the developer
picture. So there is nothing to win back at the end of a task.

**Goal:** while Encore works, you can stop it, correct it, add something or ask for something else. It reacts at
once and goes on from where it is, without starting over.

| You say or type | Encore |
|---|---|
| "Stop" | Stops. What is open stays open |
| "No, to Anna, not Mom" | Keeps what still fits, puts the rest right, goes on |
| "And turn on Wi-Fi too" | Does both |
| "Forget that, play some jazz" | Drops the first request and starts the new one from the current screen |

### What was there before

`Assistant.add()` already passes your words to the AI as a correction. What is missing:

- **You can hardly reach it.** Encore can't hear you while it watches the live picture, because iOS allows only one
  of the two. The working screen has no text field, only Stop.
- **It reacts late.** New words are noticed only when the AI's next line arrives, not while Encore waits, looks for a
  word on screen or types.
- **A message can still go out.** During the 3 seconds of "About to send", only Stop is checked. "No, to Anna"
  doesn't hold the message back.
- **The safety check can miss the change.** It gets only the first 600 characters of the request, with changes at
  the end. Nothing tells it that a newer wish cancels an older one, so the old request still counts as permission.
- **Words can get lost** when you say them just as a task ends.

### 11.1 React at once, and safely

- Run each round (the AI's answer and its steps) as a job of its own. A change ends that job, not the whole task, so the
  connection and everything done so far stay.
- A touch already under way finishes. Nothing after it starts. Text that is half typed is reported as half typed.
- A change closes an open "Needs your OK" and cancels a message that is about to be sent. An old yes never counts
  for the changed request.
- Then look at the screen afresh, and give the AI three things: what was done, your new words, the new picture.
  Repeat counters and the limit of 40 steps start again.
- Keep the first request and the changes apart, in a new `Brain/Wish.swift` that can be tested without a phone. The AI
  and the safety check both get them in order, with the rule that the newest wins. The newest is never cut off.
- What can be undone, Encore puts right if the change needs it. If something was already sent, it says so.

**Done when:** new checks in `Tests/run.sh` fail on the old code and pass on the new: a change to another person takes away
the permission for the first, a long request keeps its newest change, and half-typed text is reported. On the iPhone,
a change during "About to send" sends nothing, using a made-up button and no real message.

### 11.2 Tap the island, then say or type it

Tapping the Dynamic Island opens Encore, and opening Encore already pauses the task. Build on that:

- Pause immediately, not only after the current steps.
- The paused screen shows your request, a field "What should change?", and **Continue** and **Stop**. Typing
  something turns Continue into **Change**.
- With Talk on, Encore ends the live picture and listens there. Speaking is enough, without a button. Then it
  brings the live picture back and returns to the app it was in.
- Encore sometimes comes to the front by itself, for a question. That must not count as you opening it.

This needs no new button in the island and works with Talk off as well.

**Done when:** in 10 of 10 runs on the iPhone, a typed change is followed after a pause, and in 5 of 5 a spoken one.

### 11.3 Say it without touching the phone

This is the part closest to Skydive, and the uncertain one. To hear you in another app, Encore has to work from
single screenshots instead of the live picture, which is slower. By how much isn't known: the 27.3 and 13.5 seconds
measured earlier include other improvements too.

1. Measure the same three tasks with and without the live picture (`ENCORE_STILL`), three times each, with
   the iPhone cool. Check that the microphone really hears during all of it.
2. Then decide. Suggestion: if it adds less than about a quarter to the time, use screenshots whenever Talk is on.
   If it adds more, make it a setting, "Listen while working", off at first.
3. During a task everything heard now counts as yours, also people nearby or a video. Give it the same AI check as
   between tasks (about 0.45 s), and tell that check what Encore is doing. "Stop" skips the check.
4. While you speak and while that check runs, harmless steps go on, but nothing is sent, deleted or paid.

**Done when:** from another app, "no, the other one" is followed in 9 of 10 tries, talk between other people changes nothing
in 10 of 10, and step 8's test (start, correct and stop by voice) passes.

### 11.4 Just after the end

- Words that arrive while a task is ending are kept and followed.
- For 2 minutes after a task, the next request also gets what was just asked and done, so "make it 7 instead"
  works. A request about something else ignores it. Permission is not carried over: sending again has to be asked for again.

**Done when:** a follow-up works in 5 of 5 tries, and an unrelated request isn't affected in 5 of 5.

### Testing

- New switch `ENCORE_CHANGE`: gives a change at a set time in a scripted or real task, so timing can be repeated
  without a voice. Try it while the AI thinks, while typing, during a wait, at a question and during "About to send".
- Log the time from the change until the last touch ends, and until the next step starts. Aim: nothing new starts
  after the change, and the next step comes after one AI answer.
- Let every run end by itself, and leave time between them.

### Not part of this

- Noticing that you touch the screen yourself. Encore sees only that the app or the picture changed. Open Encore
  to pause it.
- Two tasks at the same time. A new wish joins the running task or replaces it.

## Step 12. Share it with a few people

Not started. Needs step 4 first: Encore's own VPN and Apple's $99 membership. Until then, others can build Encore for their own iPhone
with `./install.sh iphone`.

[AppDrop](https://docs.appdrop.app/) shares an iPhone app with a link. Researched on 27 December 2026 from its documentation and the code
of its website. No Encore build has been uploaded or installed through it.

| Who signs | Encore's VPN | Dynamic Island | Lasts |
|---|---|---|---|
| You, and you approve each iPhone | Should work | Yes | Up to a year |
| The recipient, paid Apple account | Yes | Yes | About a year |
| The recipient, free Apple account | No, AppDrop refuses the app | No | 7 days |

**Choice:** you sign and approve each iPhone. Recipients need no Apple account. Apple normally allows 100 iPhones a year this way. AppDrop's
website has this, its documentation doesn't mention it, so try it before counting on it.

Before anyone gets the link:

- **Names of background tasks.** AppDrop changes the bundle id when the recipient signs, and may when you do. `TaskHold.swift` and
  `SelfPair.swift` make their names from the running id, while the allowed names are fixed when Encore is built. If the two differ, pairing
  and long tasks can fail. Read the allowed names from the app's Info.plist instead, with a test.
- **Two VPNs.** iOS runs one at a time, and AppDrop installs and updates through its own. Check that Encore's VPN and AppDrop's can take
  turns, and tell people that updates wait until AppDrop's is on.
- **Your signing key.** Approving iPhones yourself gives AppDrop's server an App Store Connect key. Use one made only for this, and revoke it
  when you stop.
- **First start.** Recipients still need iOS 27, Developer Mode, pairing and their own OpenRouter key. Try it with someone who hasn't
  seen Encore.
- AppDrop was announced as an alpha. Keep the build it was given, so another way of sharing stays possible.

Order: one build on a second iPhone, then 5 to 10 people.

**Done when:** someone else installs Encore from the link, without a Mac or your help, finishes one task, and gets an update.

## Known limits

- iOS updates can break it, because it uses developer controls that Apple does not offer for this purpose.
- The phone must be unlocked while Encore works.
- Reinstall every 7 days on a free account, or about once a year on a paid one.
- The AI's thinking time will be the main wait. A similar app measured 6 to 22 seconds per request.
  Learning helps with repeated tasks, not new ones.
- After an iPhone restart, Clash Mi stays off until you turn it on again.
- The first look after opening an app still takes 2 to 3 seconds.
- After about ten test runs in an hour the iPhone got very slow. A restart fixed it; the cause isn't proven.
- One tester of a similar app on iOS 27.2.1 could not connect. On your iPhone, with the same version, it works.
