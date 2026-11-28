package api_test

import (
	"net/http"
	"testing"
	"time"
)

// Streak restore over HTTP (docs/streak.md). The user studies on Monday,
// misses Tuesday and comes back on Wednesday.

func (e *unlockEnv) missOneDay(t *testing.T) (missed string) {
	t.Helper()
	now := time.Date(2026, 11, 23, 3, 0, 0, 0, time.UTC) // Monday 10:00 WIB
	e.memory.SetGamificationClock(func() time.Time { return now })
	e.finishPracticeLesson(t, "kaigo-01")
	now = now.AddDate(0, 0, 2) // Wednesday
	return "2026-11-24"
}

func streakItem(day string) string {
	return `{"kind":"streak-restore","itemId":"` + day + `"}`
}

func TestWatchingAnAdRestoresAMissedStreakDay(t *testing.T) {
	e := newUnlockEnv(t, "")
	missed := e.missOneDay(t)

	before := e.data(t, e.do(http.MethodGet, "/v1/me/streak", ""), http.StatusOK)
	restore, _ := before["restore"].(map[string]any)
	if before["current"] != float64(0) || restore == nil || restore["streakIfRestored"] != float64(2) {
		t.Fatalf("streak before = %v", before)
	}
	if _, ok := before["freeRestoresLeft"]; ok {
		t.Fatalf("free users must not see the Lifetime allowance: %v", before)
	}
	if body := e.errorBody(t, e.do(http.MethodPost, "/v1/unlocks/fallback", streakItem(missed)), http.StatusForbidden); body["code"] != "streak_no_fallback" {
		t.Fatalf("fallback = %v", body)
	}

	claimed := e.watchAdFor(t, "streak-restore", missed, "tx-streak")
	streak, _ := claimed["streak"].(map[string]any)
	if claimed["unlocked"] != true || streak["current"] != float64(2) || streak["restore"] != nil {
		t.Fatalf("claim = %v", claimed)
	}
	if body := e.errorBody(t, e.do(http.MethodPost, "/v1/unlocks/intents", streakItem(missed)), http.StatusUnprocessableEntity); body["code"] != "streak_not_restorable" {
		t.Fatalf("second intent = %v", body)
	}
	// A restore is not an unlock and does not use the daily unlock limit.
	list := e.data(t, e.do(http.MethodGet, "/v1/unlocks", ""), http.StatusOK)
	if items, _ := list["items"].([]any); len(items) != 0 || list["remaining"] != float64(20) {
		t.Fatalf("unlock list = %v", list)
	}
}

func TestLifetimeRestoresFreeWithinTheMonthlyAllowance(t *testing.T) {
	e := newUnlockEnv(t, "")
	missed := e.missOneDay(t)
	free := `{"day":"` + missed + `"}`
	if body := e.errorBody(t, e.do(http.MethodPost, "/v1/me/streak/restore-free", free), http.StatusPaymentRequired); body["code"] != "premium_required" {
		t.Fatalf("free restore without Lifetime = %v", body)
	}
	e.makeLifetime(t)
	before := e.data(t, e.do(http.MethodGet, "/v1/me/streak", ""), http.StatusOK)
	if before["freeRestoresLeft"] != float64(3) {
		t.Fatalf("allowance = %v", before)
	}
	data := e.data(t, e.do(http.MethodPost, "/v1/me/streak/restore-free", free), http.StatusOK)
	streak, _ := data["streak"].(map[string]any)
	if streak["current"] != float64(2) || streak["freeRestoresLeft"] != float64(2) {
		t.Fatalf("free restore = %v", data)
	}
	if body := e.errorBody(t, e.do(http.MethodPost, "/v1/me/streak/restore-free", `{"day":"2026-11-10"}`), http.StatusUnprocessableEntity); body["code"] != "streak_not_restorable" {
		t.Fatalf("old day = %v", body)
	}
}
