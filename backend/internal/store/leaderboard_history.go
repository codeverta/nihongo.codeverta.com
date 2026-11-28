package store

import (
	"context"
	"sort"
	"time"

	"nihongo-master-backend/internal/database"
)

// leaderboardHistoryWeeks is how many closed weeks GET /v1/leaderboard/history
// returns. All results stay stored, so this can be raised later.
const leaderboardHistoryWeeks = 12

// HistoryPodiumEntry is one of the top three of a closed week. Names and
// photos are the user's current ones; a user who is now hidden, excluded or
// deleted is returned as Anonymous with no name, tag or photo.
type HistoryPodiumEntry struct {
	Rank        int    `json:"rank"`
	DisplayName string `json:"displayName"`
	Tag         string `json:"tag"`
	PhotoURL    string `json:"photoUrl,omitempty"`
	XP          int    `json:"xp"`
	Anonymous   bool   `json:"anonymous"`
}

// LeaderboardHistoryWeek is one closed week, newest first in the response.
type LeaderboardHistoryWeek struct {
	WeekStart  time.Time            `json:"weekStart"`
	WeekEndsAt time.Time            `json:"weekEndsAt"`
	Podium     []HistoryPodiumEntry `json:"podium"`
	// Me is the signed-in viewer's final rank that week, if they had one.
	Me *WeeklyResult `json:"me,omitempty"`
}

type podiumResult struct {
	UserID string
	Rank   int
	XP     int
}

// rememberPodiumLocked keeps the top three of a closed week for stores
// without a database (development and tests).
func (s *MemoryStore) rememberPodiumLocked(week string, results []database.WeeklyResult) {
	podium := make([]podiumResult, 0, 3)
	for _, r := range results {
		if r.Rank <= 3 {
			podium = append(podium, podiumResult{r.UserID, r.Rank, r.XP})
		}
	}
	if s.lb.podiums == nil {
		s.lb.podiums = map[string][]podiumResult{}
	}
	s.lb.podiums[week] = podium
	if s.lb.myHistory == nil {
		s.lb.myHistory = map[string]map[string]WeeklyResult{}
	}
	for _, r := range results {
		mine := s.lb.myHistory[r.UserID]
		if mine == nil {
			mine = map[string]WeeklyResult{}
			s.lb.myHistory[r.UserID] = mine
		}
		mine[week] = WeeklyResult{WeekStart: week, Rank: r.Rank, XP: r.XP}
	}
}

// LeaderboardHistory returns the podium of the last closed weeks, newest
// first, plus viewerID's own rank in each (viewerID may be empty for guests).
func (s *MemoryStore) LeaderboardHistory(ctx context.Context, viewerID string) ([]LeaderboardHistoryWeek, error) {
	current := leaderboardWeekStart(s.gamificationNow())
	oldest := weekKey(current.AddDate(0, 0, -7*leaderboardHistoryWeeks))
	newest := weekKey(current) // exclusive: the running week has no result

	podiums := map[string][]podiumResult{}
	mine := map[string]WeeklyResult{}
	if s.gamificationDB != nil {
		var rows []database.WeeklyResult
		if err := s.ormDB.WithContext(ctx).
			Where("week_start >= ? AND week_start < ? AND rank_position <= 3", oldest, newest).
			Find(&rows).Error; err != nil {
			return nil, err
		}
		for _, r := range rows {
			podiums[r.WeekStart] = append(podiums[r.WeekStart], podiumResult{r.UserID, r.Rank, r.XP})
		}
		if viewerID != "" {
			var own []database.WeeklyResult
			if err := s.ormDB.WithContext(ctx).
				Where("user_id = ? AND week_start >= ? AND week_start < ?", viewerID, oldest, newest).
				Find(&own).Error; err != nil {
				return nil, err
			}
			for _, r := range own {
				mine[r.WeekStart] = WeeklyResult{WeekStart: r.WeekStart, Rank: r.Rank, XP: r.XP}
			}
		}
	}

	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.gamificationDB == nil {
		for week, podium := range s.lb.podiums {
			if week >= oldest && week < newest {
				podiums[week] = podium
			}
		}
		for week, result := range s.lb.myHistory[viewerID] {
			if week >= oldest && week < newest {
				mine[week] = result
			}
		}
	}

	weeks := make([]string, 0, len(podiums))
	for week := range podiums {
		weeks = append(weeks, week)
	}
	sort.Sort(sort.Reverse(sort.StringSlice(weeks)))
	history := make([]LeaderboardHistoryWeek, 0, len(weeks))
	for _, week := range weeks {
		start, err := parseWeekKey(week)
		if err != nil {
			continue
		}
		podium := podiums[week]
		sort.Slice(podium, func(i, j int) bool { return podium[i].Rank < podium[j].Rank })
		entry := LeaderboardHistoryWeek{WeekStart: start.UTC(), WeekEndsAt: start.AddDate(0, 0, 7).UTC(), Podium: make([]HistoryPodiumEntry, 0, len(podium))}
		for _, p := range podium {
			entry.Podium = append(entry.Podium, s.historyEntryLocked(p))
		}
		if result, ok := mine[week]; ok && viewerID != "" {
			result := result
			entry.Me = &result
		}
		history = append(history, entry)
	}
	return history, nil
}

func (s *MemoryStore) historyEntryLocked(p podiumResult) HistoryPodiumEntry {
	entry := HistoryPodiumEntry{Rank: p.Rank, XP: p.XP}
	_, a, found := s.accountByIDLocked(p.UserID)
	if !found || !s.leaderboardEligibleLocked(p.UserID) {
		entry.Anonymous = true
		return entry
	}
	entry.DisplayName = leaderboardDisplayName(a.profileDisplayName())
	entry.Tag = leaderboardTag(p.UserID)
	entry.PhotoURL = a.profilePhotoURL()
	return entry
}
