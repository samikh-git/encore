# Encore for iPhone: plan for the VPN version

Status: not started. Written 25 December 2026.

**Goal:** Encore runs on the iPhone alone. You ask for something, it sees the screen, taps and types
in other apps, and gets faster at things it has done before.

**How it works:** Encore pairs with its own phone. A small VPN on the phone sends Encore's requests
back to the phone, where Apple's developer controls carry them out. The VPN carries no other traffic.

## Where we are

| Part | State |
|---|---|
| Pairing, connecting, opening an app, tapping | Written, never run on an iPhone |
| Encore's own VPN (`Route`) | Written, never run on an iPhone |
| Library that talks to Apple's controls (`Native`) | Never compiled here |
| Test screens and Calculator test | Written; screens checked as images only |
| Swipe, type, paste, screenshot, list of on-screen items | In the library, not connected to the app |
| Installing Apple's control files from the phone | In the library, not connected to the app |
| AI, voice, safety checks, learning | Mac only |

## Decisions for you

1. **When to pay the $99.** Encore's own VPN needs Apple's paid membership.
   - *Recommended:* test first with a free account and the free Clash Mi VPN app, then pay once
     a tap works. This route is unconfirmed. If only the Clash Mi link fails, that says nothing about
     Encore's own VPN, and you would then decide whether to pay to find out.
   - *Alternative:* pay first and test Encore's own VPN directly. Fewer moving parts, but the money is
     spent before we know it works on your phone.
2. **Who can use it.** This plan assumes only you. Sharing through TestFlight would be a later project.

## Step 1. Get ready

You:
- Tell me the iPhone model and iOS version. This version needs iOS 27.
- Update macOS to 26.6 or later, then install Xcode 27.
- Turn on Developer Mode on the iPhone.
- Sign in to Xcode with your Apple account.
- Free route only: install Clash Mi.

Me, after you approve the download: fetch Rust 1.95.0, its iPhone target and the library's packages.

**Done when:** Xcode sees the iPhone.

## Step 2. Build it

- Compile the library and the app, and fix what only Xcode can find.
- Before the first tap, connect the control-file install, so a missing file is not mistaken for a
  failed test. It downloads files from a community mirror, checks them, and sends device details to
  Apple for authorization. The app says so before it starts.
- Set the position of Calculator's 5 key from a real screenshot. It is an estimate today.

**Done when:** Encore opens on the iPhone.

## Step 3. Prove one tap

Unplugged from the Mac: pair, tap Encore's own square, open Calculator, press 5. Repeat 10 times.

**Done when:** at least 9 of 10 runs press 5, and none taps in the wrong app.

**Stop here if it fails** after the known fixes (Wi-Fi, restart, pairing again). The fallback is the
test-app version, which needs no VPN. The AI and learning work would not have started, so little is lost.

## Step 4. Switch to Encore's own VPN

Skip this if you paid first. You join Apple's developer program, and I build with
`Tools/prepare.sh` instead of `Tools/prepare.sh free`.

**Done when:** step 3 passes again with Clash Mi removed.

## Step 5. Make it dependable

- After a phone restart: reconnect and reload the control files without the Mac.
- On cellular alone: guide you through the short Airplane Mode step. The connection then stays open.
- With another VPN on: say so clearly. iOS normally runs one at a time.
- A Stop control that works from any app, and an automatic stop when the phone locks.

**Done when:** each case either recovers or says exactly what to do.

## Step 6. See and act

- Watch the screen after you allow screen sharing, and send only the pictures the AI needs.
- Connect swipe, type, paste and Home.
- Before each action, check that the expected app is still in front.
- Measure the on-screen item list. It can take up to 30 seconds and may scroll the page, so it may
  suit only some checks. This decides how step 7 works.

**Done when:** a fixed script, without AI, opens Notes and types a line correctly.

## Step 7. Add the AI, with safety checks first

- Rewrite the Mac agent's main loop in Swift. The Mac version is Python and stays unchanged.
- Move the safety checks first: ask before sending, buying, deleting or changing permissions, and
  never type into password fields. No answer always means no.
- If button names are not available fast enough, ask you whenever Encore cannot tell what a button does.
- Keep the OpenRouter key in the iPhone's Keychain. You enter it yourself.
- Tell you plainly that pictures of your screen go to the AI provider.

**Done when:** five everyday tasks work, and every risky test action stops to ask.

## Step 8. Voice

Talk to Encore and hear short replies. Live listening stays off by default, as on the Mac.

**Done when:** you can start, correct and stop a task by voice from another app.

## Step 9. Learning and speed

- Move over the memory notes and the review that runs after a task, in parallel, never blocking the next one.
- Replay known steps without waiting for the AI, checking the screen at each step.
- Keep iPhone notes separate from Mac notes, because the steps differ.

**Done when:** a repeated task is measurably faster the second time, and still correct after an app's
layout changes.

## Step 10. Finish the design

Apply the Mac app's Swiss design to the real screens: ask, working, needs your OK, done, problem,
memory, settings. Setup is done with buttons, never Terminal.

**Done when:** a fresh install can be set up without reading instructions elsewhere.

## Known limits

- iOS updates can break it, because it uses developer controls that Apple does not offer for this purpose.
- The phone must be unlocked while Encore works.
- Reinstall every 7 days on a free account, or about once a year on a paid one.
- The AI's thinking time will be the main wait. A similar app measured 6 to 22 seconds per request.
  Learning helps with repeated tasks, not new ones.
- One tester of a similar app on iOS 27.2.1 could not connect. Step 3 exists to find that out early.
