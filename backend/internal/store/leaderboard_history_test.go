package store

import (
	"context"
	"fmt"
	"testing"
	"time"
)

func TestLeaderboardHistoryShowsPodiumWithCurrentNamesAndViewerRank(t *testing.T) {
	s, now := newLeaderboardStore(t)
	ids := map[string]string{}
	for i, n := range []string{"A", "B", "C", "D"} {
		ids[n] = addLeaderboardAccount(s, n)
		for j := 0; j < 4-i; j++ {
			passLesson(t, s, ids[n], fmt.Sprintf("l%d", j), now.Add(time.Duration(i)*time.Minute))
		}
	}
	// Monday 00:00 WIB closes the week of 2026-11-16.
	*now = time.Date(2026, 11, 22, 17, 0, 0, 0, time.UTC)
	if err := s.CloseLeaderboardWeeks(context.Background()); err != nil {
		t.Fatal(err)
	}

	// After the week closed: A renames, B hides from the leaderboard.
	*now = now.Add(time.Hour)
	if _, err := s.UpdateProfile(ids["A"], "Juara Satu", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.SetLeaderboardHidden(ids["B"], true); err != nil {
		t.Fatal(err)
	}

	history, err := s.LeaderboardHistory(context.Background(), ids["D"])
	if err != nil {
		t.Fatal(err)
	}
	if len(history) != 1 {
		t.Fatalf("want one closed week, got %+v", history)
	}
	week := history[0]
	if got := weekKey(week.WeekStart); got != "2026-11-16" || len(week.Podium) != 3 {
		t.Fatalf("unexpected week %+v", week)
	}
	first, second, third := week.Podium[0], week.Podium[1], week.Podium[2]
	if first.Rank != 1 || first.DisplayName != "Juara Satu" || first.XP != 200 || first.Anonymous {
		t.Fatalf("first place must use the current name: %+v", first)
	}
	if !second.Anonymous || second.DisplayName != "" || second.Tag != "" || second.XP != 150 {
		t.Fatalf("hidden user must be anonymous: %+v", second)
	}
	if third.DisplayName != "C" {
		t.Fatalf("third place: %+v", third)
	}
	if week.Me == nil || week.Me.Rank != 4 || week.Me.XP != 50 {
		t.Fatalf("viewer outside the podium still sees their rank: %+v", week.Me)
	}

	guest, err := s.LeaderboardHistory(context.Background(), "")
	if err != nil || len(guest) != 1 || guest[0].Me != nil {
		t.Fatalf("guest history %+v, %v", guest, err)
	}

	// Thirteen weeks later the week falls out of the 12-week window.
	*now = now.AddDate(0, 0, 7*13)
	old, err := s.LeaderboardHistory(context.Background(), ids["D"])
	if err != nil || len(old) != 0 {
		t.Fatalf("weeks older than 12 must be dropped: %+v, %v", old, err)
	}
}
