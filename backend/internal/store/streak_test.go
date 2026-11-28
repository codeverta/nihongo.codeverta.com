package store

import (
	"errors"
	"fmt"
	"testing"
	"time"
)

// streakClock is Monday 2026-11-02 10:00 WIB.
var streakClock = time.Date(2026, 11, 2, 3, 0, 0, 0, time.UTC)

func studyOn(t *testing.T, s *MemoryStore, user string, at time.Time) {
	t.Helper()
	passLesson(t, s, user, fmt.Sprintf("streak-%d", at.Unix()), at)
}

func TestRestoreOfferJoinsRunsWithinSevenDays(t *testing.T) {
	s, now := newLeaderboardStore(t)
	*now = streakClock
	user := addLeaderboardAccount(s, "Rina")
	for i := 0; i < 5; i++ { // Mon 2 .. Fri 6
		studyOn(t, s, user, streakClock.AddDate(0, 0, i))
	}
	// Misses Sat 7 and Sun 8, comes back Mon 9 and Tue 10.
	studyOn(t, s, user, streakClock.AddDate(0, 0, 7))
	studyOn(t, s, user, streakClock.AddDate(0, 0, 8))
	*now = streakClock.AddDate(0, 0, 8)

	summary := s.Streak(user)
	if summary.Current != 2 || summary.Best != 5 || !summary.StudiedToday {
		t.Fatalf("before restore: %+v", summary)
	}
	offer := summary.Restore
	if offer == nil || fmt.Sprint(offer.MissedDays) != "[2026-11-07 2026-11-08]" || offer.StreakIfRestored != 9 {
		t.Fatalf("offer = %+v", offer)
	}
	if want := time.Date(2026, 11, 14, 17, 0, 0, 0, time.UTC); !offer.Deadline.Equal(want) {
		t.Fatalf("deadline = %s, want end of Sat 14 Nov WIB", offer.Deadline)
	}

	if _, err := s.RestoreStreakDay(user, "2026-11-08", false); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RestoreStreakDay(user, "2026-11-08", false); !errors.Is(err, ErrStreakNotRestorable) {
		t.Fatalf("restoring twice: %v", err)
	}
	result, err := s.RestoreStreakDay(user, "2026-11-07", false)
	if err != nil {
		t.Fatal(err)
	}
	if result.Streak.Current != 9 || result.Streak.Best != 9 || result.Streak.Restore != nil {
		t.Fatalf("after restore: %+v", result.Streak)
	}
	// 3 and 7 were reached by this joined run; 3 was already paid on Wed 4.
	if result.Milestone != 7 || result.BonusXP != 50 {
		t.Fatalf("milestone = %d, bonus = %d", result.Milestone, result.BonusXP)
	}
	restored := 0
	for _, d := range result.Streak.Days {
		if d.Status == "restored" {
			restored++
		}
	}
	if restored != 2 || s.Gamification(user).ActiveDays != 7 {
		t.Fatalf("restored days must not count as active days: %d restored, %d active", restored, s.Gamification(user).ActiveDays)
	}

	other := addLeaderboardAccount(s, "Budi")
	*now = streakClock
	studyOn(t, s, other, streakClock)
	// First missed day Tue 3: restorable through Tue 10, gone on Wed 11.
	*now = streakClock.AddDate(0, 0, 9)
	if offer := s.Streak(other).Restore; offer != nil {
		t.Fatalf("offer after the window: %+v", offer)
	}
	*now = streakClock.AddDate(0, 0, 8)
	if offer := s.Streak(other).Restore; offer == nil || len(offer.MissedDays) != 7 {
		t.Fatalf("offer on the last day: %+v", offer)
	}
}

func TestStreakMilestonePaysOncePerRunAndSkipsTheWeeklyBoard(t *testing.T) {
	s, now := newLeaderboardStore(t)
	*now = streakClock
	user := addLeaderboardAccount(s, "Citra")
	var xp int
	for i := 0; i < 3; i++ {
		*now = streakClock.AddDate(0, 0, i)
		s.mu.Lock()
		gain, err := s.recordStudyLocked(user, studyEvent{ID: fmt.Sprintf("m%d", i), Kind: "lesson", Subject: "grammar", LessonID: fmt.Sprintf("m%d", i), Score: 100, Answered: 5, Seconds: 30, At: *now})
		s.mu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		if !gain.StreakExtended {
			t.Fatalf("day %d did not extend the streak: %+v", i, gain)
		}
		if i == 2 && (gain.StreakMilestone != 3 || gain.StreakBonusXP != 20 || gain.Awarded != 50) {
			t.Fatalf("third day gain = %+v", gain)
		}
		if i < 2 && gain.StreakMilestone != 0 {
			t.Fatalf("day %d paid a milestone: %+v", i, gain)
		}
		xp = gain.Total
	}
	if xp != 3*50+20 {
		t.Fatalf("total XP %d", xp)
	}
	me := s.MyLeaderboard(user)
	if me.Week.XP != 150 || me.All.XP != 170 {
		t.Fatalf("bonus must count all-time but not weekly: week %d, all %d", me.Week.XP, me.All.XP)
	}
	// A second activity the same day does not pay again.
	studyOn(t, s, user, *now)
	if s.Gamification(user).XP != 170+50 {
		t.Fatalf("milestone paid twice: %d", s.Gamification(user).XP)
	}
}

func TestExistingLongStreakIsNotBackPaid(t *testing.T) {
	s, now := newLeaderboardStore(t)
	user := addLeaderboardAccount(s, "Dewi")
	s.mu.Lock()
	state := newGamificationState()
	for i := 0; i < 20; i++ {
		state.Days[streakClock.AddDate(0, 0, i).In(studyLocation).Format(dayLayout)] = 60
	}
	s.gamification[user] = state
	s.mu.Unlock()
	*now = streakClock.AddDate(0, 0, 20)
	studyOn(t, s, user, *now) // day 21: crosses nothing new
	if got := s.Gamification(user).XP; got != 50 {
		t.Fatalf("an existing 20-day streak was back-paid: XP %d", got)
	}
}

func TestLifetimeFreeRestoresAreLimitedPerMonth(t *testing.T) {
	s, now := newLeaderboardStore(t)
	*now = streakClock
	user := addLeaderboardAccount(s, "Eka")
	studyOn(t, s, user, streakClock)
	*now = streakClock.AddDate(0, 0, 5) // missed Tue 3 .. Fri 6
	for _, day := range []string{"2026-11-03", "2026-11-04", "2026-11-05"} {
		if _, err := s.RestoreStreakDay(user, day, true); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.RestoreStreakDay(user, "2026-11-06", true); !errors.Is(err, ErrStreakFreeQuota) {
		t.Fatalf("fourth free restore: %v", err)
	}
	// Beyond the allowance a Lifetime user can still watch an ad.
	result, err := s.RestoreStreakDay(user, "2026-11-06", false)
	if err != nil || result.Streak.Current != 5 || *result.Streak.FreeRestoresLeft != 0 {
		t.Fatalf("ad restore after allowance: %+v, %v", result.Streak, err)
	}
	// A new month brings a new allowance.
	*now = time.Date(2026, 12, 1, 3, 0, 0, 0, time.UTC)
	if left := *s.Streak(user).FreeRestoresLeft; left != StreakFreeRestoresPerMonth {
		t.Fatalf("December allowance = %d", left)
	}
}
