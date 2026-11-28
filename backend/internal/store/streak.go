package store

import (
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"time"
)

// Streak restore and milestones (docs/streak.md).
const (
	// streakRestoreWindowDays: a missed day can be restored until the end of
	// the seventh day after the first missed day, even if the user already
	// studied again in between (the two runs are joined).
	streakRestoreWindowDays = 7
	// StreakFreeRestoresPerMonth is the Lifetime allowance of days restored
	// without an ad per calendar month (study timezone). Beyond it, Lifetime
	// users watch an ad like everyone else.
	StreakFreeRestoresPerMonth = 3
	// streakCalendarDays is how much history GET /v1/me/streak returns.
	streakCalendarDays = 120

	xpSourceStreakMilestone = "streak_milestone"
)

// StreakMilestone is one streak length with a one-time badge and a bonus
// paid each time a new run reaches it.
type StreakMilestone struct {
	Days    int  `json:"days"`
	BonusXP int  `json:"bonusXp"`
	Reached bool `json:"reached"`
}

var streakMilestones = []StreakMilestone{
	{Days: 3, BonusXP: 20}, {Days: 7, BonusXP: 50}, {Days: 14, BonusXP: 100},
	{Days: 30, BonusXP: 200}, {Days: 50, BonusXP: 300}, {Days: 100, BonusXP: 500},
	{Days: 365, BonusXP: 1000},
}

var (
	// ErrStreakNotRestorable: the day is not in the current restorable gap
	// (already studied/restored, outside the 7-day window, or no streak).
	ErrStreakNotRestorable = errors.New("streak day cannot be restored")
	// ErrStreakFreeQuota: the Lifetime free restores of this month are used.
	ErrStreakFreeQuota = errors.New("free streak restores used up this month")
)

// StreakDay is one calendar day: studied, restored, missed or today (not
// studied yet, still possible).
type StreakDay struct {
	Date   string `json:"date"`
	Status string `json:"status"`
}

// StreakRestoreOffer lists the missed days that can still be restored.
type StreakRestoreOffer struct {
	MissedDays []string `json:"missedDays"`
	// Deadline is when the offer ends (start of the eighth day after the
	// first missed day, in the study timezone).
	Deadline         time.Time `json:"deadline"`
	StreakIfRestored int       `json:"streakIfRestored"`
}

// StreakSummary is GET /v1/me/streak.
type StreakSummary struct {
	Current       int                 `json:"current"`
	Best          int                 `json:"best"`
	StudiedToday  bool                `json:"studiedToday"`
	Today         string              `json:"today"`
	Timezone      string              `json:"timezone"`
	Days          []StreakDay         `json:"days"`
	Restore       *StreakRestoreOffer `json:"restore"`
	Milestones    []StreakMilestone   `json:"milestones"`
	NextMilestone *StreakMilestone    `json:"nextMilestone"`
	// FreeRestoresLeft is this month's remaining free days; the API only
	// returns it to Lifetime users.
	FreeRestoresLeft     *int `json:"freeRestoresLeft,omitempty"`
	FreeRestoresPerMonth int  `json:"freeRestoresPerMonth"`
}

// StreakRestoreResult is returned after one day was restored.
type StreakRestoreResult struct {
	Streak StreakSummary `json:"streak"`
	// Milestone is the largest milestone this restore reached (0 if none),
	// and BonusXP what it paid.
	Milestone int `json:"milestone"`
	BonusXP   int `json:"bonusXp"`
}

const dayLayout = "2006-01-02"

// streakDay reports whether a day keeps the streak alive: studied or restored.
func streakDay(state *gamificationState, day string) bool {
	if _, ok := state.Days[day]; ok {
		return true
	}
	_, ok := state.RestoredDays[day]
	return ok
}

func studyDate(at time.Time, location *time.Location) time.Time {
	local := at.In(location)
	return time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, location)
}

// currentRun is the streak that is still alive at now (it may end yesterday
// when today has no activity yet) and the date it started.
func currentRun(state *gamificationState, now time.Time) (length int, start string) {
	location := studyTimezone(state)
	date := studyDate(now, location)
	if !streakDay(state, date.Format(dayLayout)) {
		date = date.AddDate(0, 0, -1)
	}
	for streakDay(state, date.Format(dayLayout)) {
		length++
		start = date.Format(dayLayout)
		date = date.AddDate(0, 0, -1)
	}
	return length, start
}

func studyStreaks(state *gamificationState, now time.Time) (int, int) {
	dates := make([]string, 0, len(state.Days)+len(state.RestoredDays))
	for day := range state.Days {
		dates = append(dates, day)
	}
	for day := range state.RestoredDays {
		if _, studied := state.Days[day]; !studied {
			dates = append(dates, day)
		}
	}
	sort.Strings(dates)
	best, run := 0, 0
	previous := time.Time{}
	location := studyTimezone(state)
	for _, day := range dates {
		date, err := time.ParseInLocation(dayLayout, day, location)
		if err != nil {
			continue
		}
		if date.Equal(previous.AddDate(0, 0, 1)) {
			run++
		} else {
			run = 1
		}
		if run > best {
			best = run
		}
		previous = date
	}
	current, _ := currentRun(state, now)
	return current, best
}

// streakRestoreOffer finds the most recent gap that may still be restored:
// the missing days right before the current run (or before yesterday when
// the user has not come back yet), preceded by an earlier streak day, whose
// first missing day is at most seven days ago.
func streakRestoreOffer(state *gamificationState, now time.Time) *StreakRestoreOffer {
	location := studyTimezone(state)
	today := studyDate(now, location)
	oldestAllowed := today.AddDate(0, 0, -streakRestoreWindowDays)
	date := today.AddDate(0, 0, -1)
	for streakDay(state, date.Format(dayLayout)) {
		date = date.AddDate(0, 0, -1)
		if date.Before(oldestAllowed) {
			return nil // the gap behind this run is already too old
		}
	}
	gapEnd := date
	for !streakDay(state, date.Format(dayLayout)) {
		date = date.AddDate(0, 0, -1)
		if date.Before(oldestAllowed.AddDate(0, 0, -1)) {
			return nil // no earlier streak close enough to rejoin
		}
	}
	gapStart := date.AddDate(0, 0, 1)
	if gapStart.Before(oldestAllowed) {
		return nil
	}
	offer := &StreakRestoreOffer{Deadline: gapStart.AddDate(0, 0, streakRestoreWindowDays+1).UTC()}
	filled := cloneStreakDays(state)
	for d := gapStart; !d.After(gapEnd); d = d.AddDate(0, 0, 1) {
		key := d.Format(dayLayout)
		offer.MissedDays = append(offer.MissedDays, key)
		filled.RestoredDays[key] = now
	}
	offer.StreakIfRestored, _ = currentRun(filled, now)
	return offer
}

// cloneStreakDays copies only what the streak calculation reads.
func cloneStreakDays(state *gamificationState) *gamificationState {
	clone := &gamificationState{Days: state.Days, Timezone: state.Timezone, RestoredDays: map[string]time.Time{}}
	for day, at := range state.RestoredDays {
		clone.RestoredDays[day] = at
	}
	return clone
}

// applyStreakMilestones pays the milestones that the change from before to
// next crossed. A milestone is paid once per run: the run is identified by
// its first day, so rejoining a run by restoring a gap does not pay its
// earlier milestones again, and existing long streaks are not back-paid.
func applyStreakMilestones(before, next *gamificationState, at time.Time) (reached, bonus int) {
	previous, _ := currentRun(before, at)
	current, start := currentRun(next, at)
	for _, m := range streakMilestones {
		if previous >= m.Days || current < m.Days {
			continue
		}
		key := strconv.Itoa(m.Days)
		if next.MilestoneRuns[key] == start {
			continue
		}
		if next.MilestoneRuns == nil {
			next.MilestoneRuns = map[string]string{}
		}
		next.MilestoneRuns[key] = start
		bonus += m.BonusXP
		reached = m.Days
	}
	next.XP += bonus
	return reached, bonus
}

func streakMonth(state *gamificationState, now time.Time) string {
	return now.In(studyTimezone(state)).Format("2006-01")
}

func freeRestoresLeft(state *gamificationState, now time.Time) int {
	left := StreakFreeRestoresPerMonth - state.FreeRestores[streakMonth(state, now)]
	if left < 0 {
		return 0
	}
	return left
}

// SetGamificationClock replaces the clock used for XP, streaks and the
// leaderboard. Tests outside this package use it to move between days.
func (s *MemoryStore) SetGamificationClock(now func() time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.gamificationNow = now
}

func (s *MemoryStore) gamificationStateLocked(userID string) *gamificationState {
	state := s.gamification[userID]
	if state == nil {
		state = newGamificationState()
		if profile := s.profiles[userID]; profile.Timezone != "" {
			state.Timezone = profile.Timezone
		}
	}
	return state
}

// Streak returns the streak, the last 120 days, the restore offer and the
// milestones of userID.
func (s *MemoryStore) Streak(userID string) StreakSummary {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return streakSummary(s.gamificationStateLocked(userID), s.gamificationNow())
}

func streakSummary(state *gamificationState, now time.Time) StreakSummary {
	location := studyTimezone(state)
	today := studyDate(now, location)
	current, best := studyStreaks(state, now)
	summary := StreakSummary{
		Current: current, Best: best, Today: today.Format(dayLayout),
		Timezone: location.String(), Restore: streakRestoreOffer(state, now),
		FreeRestoresPerMonth: StreakFreeRestoresPerMonth,
	}
	_, summary.StudiedToday = state.Days[summary.Today]
	left := freeRestoresLeft(state, now)
	summary.FreeRestoresLeft = &left
	for d := today.AddDate(0, 0, -(streakCalendarDays - 1)); !d.After(today); d = d.AddDate(0, 0, 1) {
		key := d.Format(dayLayout)
		status := "missed"
		if _, ok := state.Days[key]; ok {
			status = "studied"
		} else if _, ok := state.RestoredDays[key]; ok {
			status = "restored"
		} else if key == summary.Today {
			status = "today"
		}
		summary.Days = append(summary.Days, StreakDay{Date: key, Status: status})
	}
	for _, m := range streakMilestones {
		m.Reached = best >= m.Days
		summary.Milestones = append(summary.Milestones, m)
		if summary.NextMilestone == nil && current < m.Days {
			next := m
			summary.NextMilestone = &next
		}
	}
	return summary
}

// StreakRestorable reports whether day can be restored now (used before an
// ad is shown, so nobody watches an ad for nothing).
func (s *MemoryStore) StreakRestorable(userID, day string) error {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return restorable(s.gamificationStateLocked(userID), day, s.gamificationNow())
}

func restorable(state *gamificationState, day string, now time.Time) error {
	offer := streakRestoreOffer(state, now)
	if offer == nil {
		return ErrStreakNotRestorable
	}
	for _, missed := range offer.MissedDays {
		if missed == day {
			return nil
		}
	}
	return ErrStreakNotRestorable
}

// RestoreStreakDay marks one missed day as restored after a verified ad, or
// for free (Lifetime, within the monthly allowance). Restoring an already
// restored day returns ErrStreakNotRestorable, so a replayed claim pays once.
func (s *MemoryStore) RestoreStreakDay(userID, day string, free bool) (StreakRestoreResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.gamificationNow()
	current := s.gamificationStateLocked(userID)
	if err := restorable(current, day, now); err != nil {
		return StreakRestoreResult{}, err
	}
	if free && freeRestoresLeft(current, now) <= 0 {
		return StreakRestoreResult{}, ErrStreakFreeQuota
	}
	raw, err := json.Marshal(current)
	if err != nil {
		return StreakRestoreResult{}, err
	}
	next := newGamificationState()
	if err = json.Unmarshal(raw, next); err != nil {
		return StreakRestoreResult{}, err
	}
	if next.RestoredDays == nil {
		next.RestoredDays = map[string]time.Time{}
	}
	next.RestoredDays[day] = now.UTC()
	if free {
		if next.FreeRestores == nil {
			next.FreeRestores = map[string]int{}
		}
		next.FreeRestores[streakMonth(next, now)]++
	}
	reached, bonus := applyStreakMilestones(current, next, now)
	unlockAchievements(next, now)
	var awards []xpAward
	if bonus > 0 {
		awards = append(awards, xpAward{bonus, xpSourceStreakMilestone})
	}
	if err = s.persistXPLocked(userID, next, awards, now); err != nil {
		return StreakRestoreResult{}, fmt.Errorf("persist streak restore: %w", err)
	}
	s.gamification[userID] = next
	s.afterStreakChangeLocked(userID, next, bonus, now)
	return StreakRestoreResult{Streak: streakSummary(next, now), Milestone: reached, BonusXP: bonus}, nil
}

// afterStreakChangeLocked refreshes the cached profile and, for a milestone
// bonus, the all-time leaderboard (never the weekly one).
func (s *MemoryStore) afterStreakChangeLocked(userID string, next *gamificationState, bonus int, now time.Time) {
	if bonus > 0 {
		s.lb.allTime[userID] = lbScore{XP: next.XP, ReachedAt: now.UTC()}
	}
	profile := s.ensureProfileLocked(userID)
	profile.XP = next.XP
	profile.Level = 1 + next.XP/500
	profile.StreakDays, _ = studyStreaks(next, now)
	s.profiles[userID] = profile
}
