# Research notice: predicting what you want to do next

**Today, Encore collects nothing for research.** There is no usage tracking in the code. To do its work, Encore does send
requests, screenshots and parts of your activity log to the model you chose, as the [README](README.md) describes. We don't receive any of it.

This page says what we want to study, the rules we will keep to, and the plan. Status: stage 1 is built and not yet judged, 26 December 2026. The
other stages are a proposal. Any change that would send data to us, or record more on your Mac, has to change this page first.

## The question

> Can Encore learn to predict the next thing you want done, better than a good language model that is simply shown the situation?

There are three ways to do it, and each has to beat the one before:

1. **A language model that sees the situation**, with the right memories in front of it. No training.
2. **A small ranking model** that learns which suggestions to trust.
3. **A trained prediction model** that learns how you work.

After that comes a second question: can people improve each other's predictions without showing each other what they do?

## What we know so far

LongNAP (March 2026) predicts a person's next actions from their screen history [1]. An AI judge scored each prediction from 0 to 1.

| Method | New weeks from the same person | People it has never seen |
|---|---|---|
| Large model, shown the situation | 0.26 | 0.22 |
| Large model, with examples from the past | 0.27 | 0.23 |
| Small model, ordinary training | 0.21 | 0.17 |
| Small model, trained to look up memories and reason | **0.38** (one model per person) | **0.26** (trained on 10 others) |

What we take from it:

- **A language model is a good start, not the ceiling.** Training on one person's history scored about 40% higher.
- **Ordinary training was worse than no training.** How the model is trained matters more than having one.
- **Your own history is worth the most.** Learning from others helped with new people, but only by about 13%.

Be careful with these numbers. It is one early paper about phones, with 20 people and about 9,100 recorded actions each for training.
For people it had never seen, only about 17% of its single guesses were mostly right.

## The stages

Each stage has a test. If it doesn't beat the stage before, we keep the simpler one.

| Stage | What is new | Needs | Go on when |
|---|---|---|---|
| **1. Memory** | Encore finds similar moments from your past, works out what you are trying to finish, then suggests | Your requests | About 600 requests have been logged |
| **2. Ranking** | A small model learns how much to trust each source | A few hundred requests | It has stopped improving, and there is enough data for stage 3 |
| **3. Your own trained model** | A small language model, trained on your history | About 5,000 to 10,000 recorded actions | It beats stage 2 on weeks it hasn't seen |
| **4. Learning together** | Macs share how to rank, never what was asked | About 600 people | The gain holds up for new people |
| **5. A shared starting model** | A prediction model trained on volunteers, which your Mac then adapts to you | 15 to 20 volunteers at first | |

Stages 1 to 3 need no other people. Stage 5 needs volunteers, not stage 4, so it can start earlier.

### Stage 1: memory and situation

Before, the model got your last 15 requests, whatever they were about. Now it gets:

- **Where you are:** the app, its controls and what you asked just before
- **Similar moments:** the same app, the same steps before it, or the same kind of goal, with what you did next and whether it worked
- **What you are trying to finish,** which it writes down first, in one line, and then uses to suggest the next step

A suggestion should also save effort. When two are about as likely, the model is told to put the one that saves more steps first.
What usually followed the same request also counts more when suggestions are ranked.

### Stage 2: ranking

About 15 numbers say how much to trust habit, similar moments, the model's guess, the step before and the time. They are learned on your Mac.

**Every request is a lesson.** When you type a request, Encore works out afterwards what it would have suggested, and whether that was right. This
matters because people can only pick what is shown. Learning from picks alone would repeat the old suggestions [2].

### Stage 3: your own trained model

- **The task:** from the last steps and similar moments, write a line of reasoning and predict the next request.
- **The reward:** wait and see what you really do. That needs no labelling by hand.
- **The model:** a small open one that works on text, not screenshots, so it can run on your Mac. Whether 16 GB is enough to train it too is something to test.
  If not, training would need a rented computer, and your history would have to go there. That is a separate choice for you.
- **The data:** requests alone come too slowly. At 20 a day, 5,000 would take over eight months. So this stage needs a *trail*
  of what you do yourself: which app, which button, which menu. Never typed text, passwords or screenshots. It gets its own switch, stays on
  your Mac, leaves out apps you name, and can be deleted with one click.

### Stages 4 and 5: learning together

**Stage 4** shares the 15 ranking numbers. They say things like "the step before matters more than the time of day" and hold no commands. The Macs
send a small change to them, the changes are added up with noise, and everyone gets the result.

| Noise in each of the 15 numbers | 600 people | 10,000 people |
|---|---|---|
| Add up first, then add noise | 0.009 | 0.0005 |
| Each Mac adds noise before sending | 0.22 | 0.05 |

This is our estimate for one round at strong privacy (epsilon 1), where one person can change the numbers by 1 at most. Noise on each Mac would
need about 360,000 people to do as well as adding up first with 600. **So: add up first.** Several rounds need more noise or more people.

To avoid having to trust one server, the changes can be split in two halves that mean nothing apart, for two independent operators.
The protocol for that, DAP, was at draft 21 on 3 December 2026 [3].

**Stage 5** trains one starting model on volunteers' trails. They sign up for this individually, look through their data before handing it over, and can withdraw.
Training a full model on everyone's Macs without collecting data is not realistic for us: Google's keyboard models used 6,500 devices
per round, from an estimated 0.8 to 16.6 million [4].

## How we test

- **Always on the future.** Learn from the earlier weeks, test on the later ones. For stages 4 and 5, also on people left out completely.
- **All methods get the same requests:** your most frequent requests, habit and model (today), memory, ranking, and the trained model.
- **What counts:** the wanted request is one of the two on the first screen. Also picks per request and seconds until the suggestions show.
  Numbers measured when the first screen had three places can't be compared directly with new ones.
- **What is enough:** at least 5 points better, with a 95% range above 0. That takes roughly 600 test requests.
- **We write the test down before we see the results,** and publish them either way.

### Two at a time

A screen of suggestions compares two of them, and the third choice is "Neither". Choices between two are easier to study than a pick from a
longer list. Which of the two is on top is left to chance, so that a liking for the place isn't mistaken for a liking for the suggestion.

Only choices between two single requests count as comparisons. "Neither" counts as one where neither was taken. A pick undone with "Back" is
left out. The first screen of suggestions never holds groups; after "Neither", groups can appear. The screens reached by spelling are not
left to chance, though a choice between two requests there is counted too.

### What Encore logs

While Pick mode is on, this goes into the activity log. While it is off, none of it is logged.

- **Each screen shown:** the app in front and what was offered in which place: requests (also those inside a group), app names, letters, or
  "Do it" and "Back". For suggestions also how likely each one was and how much of that came from your past.
- **Each pick:** what you took, or "Neither" and the like, whether by hand or by eyes, and how many seconds it took. Using "Back" to undo a
  choice is noted too. Picked letters show what you spelled.
- **Each round:** what the model thought you were trying to finish, and either the request that ran, with the number of picks and seconds, or
  why the panel closed.
- **The app each request was made in,** also for requests you didn't choose in Pick mode.

What came before a request and how it turned out can be read from the activity log Encore already keeps.

The log stays in Encore's `runs` folder on your Mac, and we don't receive it. To make suggestions, the model you chose gets some of the same
things, such as past requests with their app, what you turned down and what you spelled.

You can also pick by looking (off by default, see the [README](README.md#use)). Of this, the activity log only notes that a pick was made by
eyes. What Encore learns about your eyes is kept as numbers in its settings, and the optional dot and spot tests save their measurements,
also numbers, in files on your Mac. Camera pictures are not kept.

**First look, 25 December:** of 52 earlier requests, three guesses from the past alone would have had 13% with memory, 15% with habit and
13% with your most frequent requests. That is a difference of one request, on one day of mostly one-off requests, so it says nothing yet.
The first try with the real model showed one mistake: memory trusted ten different follow-ups as much as one that keeps coming back. That is fixed.
The report in the [README](README.md#use) repeats this test on whatever is in the log, now with two guesses instead of three, so its numbers
can't be compared directly with these.

## The rules

1. **Off until you turn it on.** The trail, sharing and volunteering each have their own switch. Encore works the same without them.
2. **Your history stays with you.** The memory, the ranking and your trained model live on your Mac. Similar moments do go to the model you
   chose, as recent requests do now. A model that runs on your Mac avoids that.
3. **You see it first.** Encore shows what it would send, in plain words. Anything you share can be stopped, and your own data deleted.
4. **Never shared in stage 4:** requests, notes, screenshots, names of files, people, windows or websites, typed text, clicks, or an identifier for you or your Mac.
5. **Your trained model is private too.** A model can give away what it was trained on, so it is never shared.
6. **A prediction is never a permission.** It only changes what is suggested. Nothing runs before "Do it", and sending, paying, deleting and
   security changes still ask.
7. **The code, the tests and the results are public,** including results that say it doesn't work.

## What can go wrong

| Risk | Answer |
|---|---|
| Suggestions keep repeating your old habits | Learn from typed requests too, and keep "Neither" |
| It feels like being watched | The trail is off by default, visible and easy to delete. A wrong guess costs one key press |
| A trap in a web page or button name teaches it something bad | Names are data, never instructions. A suggestion can still be to send something, but sending, paying and deleting always ask first |
| Someone sends false changes to steer everyone | One person's change is limited. With two operators false ones are harder to spot, so this needs testing |
| It mostly works for Mac fans who speak English | Report who took part, and measure the people it helps least |
| It becomes slow | Prepare suggestions ahead, and drop a method that takes longer than today's |

## Privacy law

This is our reading, not legal advice. Get some before stage 4 or 5.

- **Ask first.** In the EU, consent rules for reading information from someone's device also cover results that were computed on the device
  and then sent back (EDPB Guidelines 2/2023, section 3.2) [5].
- **Totals and models aren't automatically anonymous.** The EDPB's draft guidelines from July 2026 say both can sometimes give away something about
  one person [6]. So before release, someone should try to break ours.

## Still to decide

1. Is a trail of your own clicks acceptable to you, for stage 3?
2. May your history go to a rented computer for training, if your Mac can't do it?
3. Who is responsible for the data in stages 4 and 5, and in which country?
4. Are volunteers paid? Adults only is our proposal.

## Sources

1. Shaikh et al. 2026, [Learning Next Action Predictors from Human-Computer Interaction](https://arxiv.org/abs/2603.05923) (preprint)
2. Joachims et al. 2017, [Unbiased Learning-to-Rank with Biased Feedback](https://www.cs.cornell.edu/~schnabts/downloads/joachims2017ltr.pdf) (read in summary only)
3. IETF, [Distributed Aggregation Protocol](https://datatracker.ietf.org/doc/draft-ietf-ppm-dap/), draft 21
4. Xu et al. 2023, [Federated Learning of Gboard Language Models with Differential Privacy](https://arxiv.org/abs/2305.18465)
5. EDPB, [Guidelines 2/2023 on Article 5(3) of the ePrivacy Directive](https://edpb.europa.eu/system/files/2024-10/edpb_guidelines_202302_technical_scope_art_53_eprivacydirective_v2_en_0.pdf)
6. EDPB, [Guidelines 02/2026 on Anonymisation](https://www.edpb.europa.eu/system/files/2026-07/edpb_guidelines_202602_anonymisation_v1_en_0.pdf), version for consultation, paragraphs 17, 77 and 82
