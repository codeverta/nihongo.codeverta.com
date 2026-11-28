package api

import (
	"errors"
	"log"
	"net/http"
	"strings"
	"time"

	"nihongo-master-backend/internal/store"
	"nihongo-master-backend/internal/unlock"
)

// streak serves GET /v1/me/streak: current and best streak, the last 120
// days, the restore offer and milestones. The free-restore allowance is only
// included for Lifetime users.
func (s *Server) streak(w http.ResponseWriter, r *http.Request) {
	id := userID(r)
	w.Header().Set("Cache-Control", "no-store")
	summary := s.store.Streak(id)
	if !s.aiIsPremium(r, id) {
		summary.FreeRestoresLeft = nil
	}
	writeData(w, http.StatusOK, summary)
}

// writeStreakError maps the restore refusals to responses.
func writeStreakError(w http.ResponseWriter, err error) bool {
	switch {
	case errors.Is(err, store.ErrStreakNotRestorable):
		writeError(w, http.StatusUnprocessableEntity, "streak_not_restorable", "Hari ini tidak bisa dipulihkan lagi.")
	case errors.Is(err, store.ErrStreakFreeQuota):
		writeError(w, http.StatusTooManyRequests, "streak_free_quota", "Jatah pulihkan gratis bulan ini sudah habis. Tonton iklan untuk memulihkan.")
	default:
		return false
	}
	return true
}

// streakRestoreOffered checks, before an ad is shown, that the day can still
// be restored, and writes the refusal when it cannot.
func (s *Server) streakRestoreOffered(w http.ResponseWriter, id, day string) bool {
	if writeStreakError(w, s.store.StreakRestorable(id, day)) {
		return false
	}
	if !s.adsSnapshot().unlockOffered(unlock.KindStreakRestore) {
		writeError(w, http.StatusForbidden, "unlock_unavailable", "Iklan belum tersedia, coba lagi sebentar.")
		return false
	}
	return true
}

// claimStreakRestore finishes a restore ad: the verified intent is consumed
// (never an unlock), then the day is restored. A repeated claim of the same
// intent answers as already restored.
func (s *Server) claimStreakRestore(w http.ResponseWriter, r *http.Request, id, nonce, contentKey string) {
	day := strings.TrimPrefix(contentKey, string(unlock.KindStreakRestore)+":")
	deadline := time.Now().Add(s.unlocks.claimWait)
	for {
		_, err := s.unlocks.svc.ConsumeVerified(r.Context(), id, nonce)
		switch {
		case err == nil, errors.Is(err, unlock.ErrConsumed):
			result, restoreErr := s.store.RestoreStreakDay(id, day, false)
			if errors.Is(restoreErr, store.ErrStreakNotRestorable) && errors.Is(err, unlock.ErrConsumed) {
				writeData(w, http.StatusOK, map[string]any{"unlocked": true, "contentKey": contentKey, "alreadyRestored": true, "streak": s.store.Streak(id)})
				return
			}
			if writeStreakError(w, restoreErr) {
				return
			}
			if restoreErr != nil {
				log.Printf("streak restore: %v", restoreErr)
				writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
				return
			}
			writeData(w, http.StatusOK, map[string]any{"unlocked": true, "contentKey": contentKey, "streak": result.Streak, "milestone": result.Milestone, "bonusXp": result.BonusXP})
			return
		case errors.Is(err, unlock.ErrNotVerified):
			if time.Now().After(deadline) {
				writeData(w, http.StatusAccepted, map[string]any{"pending": true})
				return
			}
			select {
			case <-r.Context().Done():
				return
			case <-time.After(s.unlocks.claimPoll):
			}
		case errors.Is(err, unlock.ErrNotFound):
			writeError(w, http.StatusNotFound, "intent_not_found", "Permintaan pembukaan tidak ditemukan.")
			return
		case errors.Is(err, unlock.ErrExpired):
			writeError(w, http.StatusGone, "intent_expired", "Permintaan pembukaan sudah kedaluwarsa. Mulai lagi.")
			return
		default:
			log.Printf("streak restore consume: %v", err)
			writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
			return
		}
	}
}

// freeStreakRestore restores one day without an ad for Lifetime users, up to
// store.StreakFreeRestoresPerMonth days a month.
func (s *Server) freeStreakRestore(w http.ResponseWriter, r *http.Request) {
	id := userID(r)
	w.Header().Set("Cache-Control", "no-store")
	if s.unlocks != nil && !s.unlocks.limiter.Allow(id, unlockRequestsPerMinute, time.Now()) {
		writeError(w, http.StatusTooManyRequests, "rate_limited", "Terlalu banyak permintaan. Coba lagi sebentar.")
		return
	}
	var input struct {
		Day string `json:"day"`
	}
	if err := decodeJSON(r, &input); err != nil {
		writeError(w, http.StatusBadRequest, "invalid_json", "format permintaan tidak valid")
		return
	}
	if !s.aiIsPremium(r, id) {
		writeError(w, http.StatusPaymentRequired, "premium_required", "Pulihkan streak tanpa iklan khusus pengguna Lifetime.")
		return
	}
	result, err := s.store.RestoreStreakDay(id, input.Day, true)
	if writeStreakError(w, err) {
		return
	}
	if err != nil {
		log.Printf("free streak restore: %v", err)
		writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
		return
	}
	writeData(w, http.StatusOK, map[string]any{"streak": result.Streak, "milestone": result.Milestone, "bonusXp": result.BonusXP})
}
