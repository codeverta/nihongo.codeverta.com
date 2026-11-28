# Streak, restore and milestones

The streak is computed by the backend from the study days of a signed-in user
(`backend/internal/store/streak.go`). Guests have no streak; Beranda invites
them to sign in.

## What counts

- A day counts when the user answered at least one question (lesson, exam,
  SSW practice, practice lesson) or reviewed enough Anki cards. Unchanged from
  before.
- Days follow the user's study timezone (default Asia/Jakarta).
- A **restored** day keeps the streak alive like a studied day. It does not add
  study time or active days.

## Restore

- Only the most recent gap can be restored: the missed days right before the
  current run (or before today, if the user has not come back yet), preceded
  by an earlier streak day.
- The gap is restorable until the end of the 7th day after its first missed
  day, even if the user already studied again. Restoring joins the two runs.
- **One rewarded ad per missed day**, with no daily limit. Ads use the
  `unlockRewarded` unit and the same Google server-side verification (SSV) as
  content unlocks (`kind: streak-restore`, `itemId: YYYY-MM-DD`).
- There is no fallback when an ad cannot load. Otherwise blocking ads would
  bypass the rule.
- Lifetime users get **3 free restored days per calendar month**
  (`POST /v1/me/streak/restore-free`). After that they watch ads like everyone
  else.

## Milestones

- Milestones are 3, 7, 14, 30, 50, 100 and 365 days, worth +20, +50, +100,
  +200, +300, +500 and +1000 XP.
- Each milestone has a badge (achievement `streak-N`), unlocked once per
  account.
- The bonus XP is paid each time a new run reaches the milestone. A run is
  identified by its first day, so rejoining a run by restoring a gap does not
  pay again.
- Long streaks that existed before this feature are not back-paid.
- The bonus counts for total XP, level and the all-time leaderboard. It does
  not count for the weekly leaderboard (XP source `streak_milestone`).

## API

| Endpoint | Purpose |
| --- | --- |
| `GET /v1/me/streak` | Current/best streak, last 120 days, restore offer, milestones; `freeRestoresLeft` for Lifetime only |
| `POST /v1/unlocks/intents` `{kind:"streak-restore", itemId:day}` | Start an ad restore (refused if the day is not restorable) |
| `POST /v1/unlocks/claim` `{nonce}` | Restore the day once Google's callback has verified the ad |
| `POST /v1/me/streak/restore-free` `{day}` | Lifetime free restore |

## App

- **Beranda:** the last 7 days and a "Pulihkan streak" button. When a streak
  breaks, a dialog appears once per gap.
- **Streak screen (`/streak`):** month calendar (restored days marked with a
  shield), longest streak, next milestone, and the Lifetime free allowance.
- **Result screens:** a celebration for the first activity that extends the
  streak each day, larger when it reaches a milestone.
- **Reminder:** a local notification at 19:00 in the study timezone. It is on
  by default and the time can be changed under Notifikasi. It is only
  scheduled while the streak is at least 1 and today is not studied yet.
- **Permission:** Android notification permission is asked when the streak
  first reaches 1 day.
