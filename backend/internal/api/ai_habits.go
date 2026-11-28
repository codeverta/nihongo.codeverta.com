package api

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"nihongo-master-backend/internal/aichat"
	"nihongo-master-backend/internal/unlock"
)

// Fase 3: the daily Sensei card and the SSW roleplay.

const (
	aiDailyType    = "daily"
	aiRoleplayType = "roleplay"
)

// aiRoleplayIDPattern is "<scenarioID>.<YYYYMMDD><random>": the session
// carries the WIB day it started, which is what the daily limit counts.
var aiRoleplayIDPattern = regexp.MustCompile(`^([a-z0-9-]{1,40})\.(\d{8})([a-z0-9]{4,12})$`)

// aiDailyLocks keeps two quick taps from generating the card twice.
var aiDailyLocks sync.Map // userID -> *sync.Mutex

// aiDayID is the WIB day as YYYYMMDD.
func aiDayID(now time.Time) string {
	return strings.ReplaceAll(aichat.QuotaDay(now), "-", "")
}

type aiDailyResponse struct {
	Day  string      `json:"day"`
	Quiz aichat.Quiz `json:"quiz"`
}

// aiDaily returns today's challenge for the account, generating it once per
// WIB day. It costs one model call per active account per day and does not
// use the chat quota.
func (s *Server) aiDaily(w http.ResponseWriter, r *http.Request) {
	cfg := s.ai.config.Get()
	if !cfg.Enabled || s.ai.completer == nil {
		writeError(w, http.StatusServiceUnavailable, "ai_disabled", "Fitur Tanya AI sedang tidak tersedia.")
		return
	}
	id := userID(r)
	now := s.ai.now()
	locale := aiLocale(r)
	style, ok := aichat.ParseStyle(r.URL.Query().Get("style"))
	if !ok || !s.aiStyleAllowed(r, id, style, s.aiIsPremium(r, id)) {
		style = aichat.StyleFormal
	}
	key := aiDailyType + ":" + aiDayID(now) + "-" + locale
	lock, _ := aiDailyLocks.LoadOrStore(id, &sync.Mutex{})
	lock.(*sync.Mutex).Lock()
	defer lock.(*sync.Mutex).Unlock()

	if stored, err := s.ai.repo.RecentMessages(r.Context(), id, key, 2); err == nil {
		for i := len(stored) - 1; i >= 0; i-- {
			if stored[i].Role != aichat.RoleAssistant {
				continue
			}
			if quiz, err := aichat.ParseQuiz(stored[i].Content); err == nil {
				w.Header().Set("Cache-Control", "private, no-store")
				writeData(w, http.StatusOK, aiDailyResponse{Day: aichat.QuotaDay(now), Quiz: quiz})
				return
			}
		}
	}
	if !s.ai.limiter.Allow(id, cfg.PerMinute, now) {
		writeError(w, http.StatusTooManyRequests, "ai_rate_limited", "Terlalu cepat. Tunggu sebentar lalu coba lagi.")
		return
	}
	lesson := aichat.Lesson{Key: key, Type: aiGeneralType, Title: "Sensei"}
	system := aichat.SystemPrompt(lesson, aichat.PromptOptions{Locale: locale, Style: style, Profile: s.aiLearnerProfile(id)}, false)
	request := aichat.CompletionRequest{
		Messages:    []aichat.ChatMessage{{Role: "system", Content: system}, {Role: "user", Content: aichat.DailyInstruction(locale)}},
		MaxTokens:   aichat.QuizMaxTokens,
		Temperature: 1.0,
		JSON:        true,
	}
	ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
	defer cancel()
	var (
		completion aichat.Completion
		quiz       aichat.Quiz
		err        error
	)
	for attempt := 0; attempt < 2; attempt++ {
		completion, _, err = aichat.StreamWithRetry(ctx, s.ai.completer, request, func(string) error { return nil })
		if err != nil {
			break
		}
		if quiz, err = aichat.ParseQuiz(completion.Text); err == nil {
			break
		}
	}
	if err != nil {
		log.Printf("ai daily: %v", err)
		writeError(w, http.StatusBadGateway, "ai_upstream_error", "Tantangan hari ini belum bisa dibuat. Coba lagi sebentar lagi.")
		return
	}
	storeCtx, storeCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
	defer storeCancel()
	if err := s.ai.repo.AppendMessages(storeCtx,
		aichat.Message{UserID: id, LessonKey: key, Role: aichat.RoleUser, Chip: string(aichat.ChipDaily), Locale: locale},
		aichat.Message{
			UserID: id, LessonKey: key, Role: aichat.RoleAssistant, Chip: string(aichat.ChipDaily), Content: quiz.JSON(), Locale: locale,
			PromptTokens: completion.Usage.PromptTokens, CacheHitTokens: completion.Usage.CacheHitTokens, CompletionTokens: completion.Usage.CompletionTokens,
		}); err != nil {
		log.Printf("ai daily store: %v", err)
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeData(w, http.StatusOK, aiDailyResponse{Day: aichat.QuotaDay(now), Quiz: quiz})
}

// aiRoleplaySessionsToday counts the roleplay sessions the account started
// today (WIB) and how many it may start.
func (s *Server) aiRoleplaySessionsToday(r *http.Request, id string, premium bool) (used, limit int, nextUnlock string, err error) {
	today := aiDayID(s.ai.now())
	keys, err := s.ai.repo.AnsweredKeys(r.Context(), id, aiRoleplayType+":", aichat.ChipNone)
	if err != nil {
		return 0, 0, "", err
	}
	for _, key := range keys {
		if match := aiRoleplayIDPattern.FindStringSubmatch(strings.TrimPrefix(key, aiRoleplayType+":")); match != nil && match[2] == today {
			used++
		}
	}
	cfg := s.ai.config.Get()
	limit = cfg.RoleplayFreePerDay
	if premium {
		limit = cfg.RoleplayPremiumPerDay
	}
	n := 1
	for ; s.unlocks != nil; n++ {
		key, ok := unlock.Key(unlock.KindAIRoleplay, fmt.Sprintf("%s-%d", today, n))
		if !ok || !s.unlocks.svc.Allowed(r.Context(), id, key) {
			break
		}
		limit++
	}
	return used, limit, fmt.Sprintf("%s-%d", today, n), nil
}

// aiRoleplayLocked reports whether an ai-roleplay unlock ID is for today.
func (s *Server) aiRoleplayLocked(itemID string) bool {
	day, n, ok := strings.Cut(itemID, "-")
	if !ok || day != aiDayID(s.ai.now()) {
		return false
	}
	k, err := strconv.Atoi(n)
	return err == nil && k >= 1 && k <= 50
}

// aiRoleplayScenarios lists the scenarios (own sector first) and today's
// sessions left.
func (s *Server) aiRoleplayScenarios(w http.ResponseWriter, r *http.Request) {
	id := userID(r)
	premium := s.aiIsPremium(r, id)
	used, limit, _, err := s.aiRoleplaySessionsToday(r, id, premium)
	if err != nil {
		log.Printf("ai roleplay scenarios: %v", err)
		writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeData(w, http.StatusOK, map[string]any{
		"scenarios": aichat.RoleplayScenariosFor(r.URL.Query().Get("sector")),
		"maxTurns":  aichat.RoleplayMaxTurns, "sessionsLeft": max(0, limit-used), "premium": premium,
	})
}

type aiRoleplayRequest struct {
	ScenarioID string `json:"scenarioId"`
	SessionID  string `json:"sessionId"`
	Chip       string `json:"chip"` // "" for a line, "feedback" to finish
	Message    string `json:"message"`
	Style      string `json:"style"`
}

// aiRoleplayChat runs one roleplay turn (streamed) or the final feedback
// (one "feedback" event).
func (s *Server) aiRoleplayChat(w http.ResponseWriter, r *http.Request) {
	cfg := s.ai.config.Get()
	if !cfg.Enabled || s.ai.completer == nil {
		writeError(w, http.StatusServiceUnavailable, "ai_disabled", "Fitur Tanya AI sedang tidak tersedia.")
		return
	}
	var input aiRoleplayRequest
	if err := decodeJSON(r, &input); err != nil {
		writeError(w, http.StatusBadRequest, "invalid_json", "format permintaan tidak valid")
		return
	}
	scenario, ok := aichat.RoleplayScenarioByID(input.ScenarioID)
	match := aiRoleplayIDPattern.FindStringSubmatch(input.ScenarioID + "." + input.SessionID)
	if !ok || match == nil {
		writeError(w, http.StatusUnprocessableEntity, "invalid_roleplay", "Skenario roleplay tidak dikenal.")
		return
	}
	chip := aichat.Chip(input.Chip)
	if chip != aichat.ChipNone && chip != aichat.ChipFeedback {
		writeError(w, http.StatusUnprocessableEntity, "invalid_chip", "aksi cepat tidak dikenal")
		return
	}
	style, ok := aichat.ParseStyle(input.Style)
	if !ok {
		writeError(w, http.StatusUnprocessableEntity, "invalid_style", "gaya Sensei tidak dikenal")
		return
	}
	if utf8.RuneCountInString(input.Message) > aichat.MaxMessageRunes {
		writeError(w, http.StatusUnprocessableEntity, "message_too_long", fmt.Sprintf("Pesan maksimal %d karakter.", aichat.MaxMessageRunes))
		return
	}
	message := aichat.SanitizeMessage(input.Message)
	if chip == aichat.ChipNone && message == "" {
		writeError(w, http.StatusUnprocessableEntity, "message_required", "Tulis jawabanmu dulu.")
		return
	}
	id := userID(r)
	now := s.ai.now()
	if !s.ai.limiter.Allow(id, cfg.PerMinute, now) {
		writeError(w, http.StatusTooManyRequests, "ai_rate_limited", "Terlalu cepat. Tunggu sebentar lalu coba lagi.")
		return
	}
	premium := s.aiIsPremium(r, id)
	if !s.aiStyleAllowed(r, id, style, premium) {
		style = aichat.StyleFormal
	}
	key := aiRoleplayType + ":" + input.ScenarioID + "." + input.SessionID
	history, err := s.ai.repo.RecentMessages(r.Context(), id, key, 2*aichat.RoleplayMaxTurns+4)
	if err != nil {
		log.Printf("ai roleplay history: %v", err)
		writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
		return
	}
	turns := 0
	for _, h := range history {
		if h.Role == aichat.RoleUser && h.Chip == "" {
			turns++
		}
		if chip == aichat.ChipFeedback && h.Role == aichat.RoleAssistant && h.Chip == string(aichat.ChipFeedback) {
			// The card is already made: show it again for free.
			if feedback, err := aichat.ParseRoleplayFeedback(h.Content); err == nil {
				if stream, err := newSSEStream(w); err == nil {
					_ = stream.send("feedback", map[string]any{"feedback": feedback})
					_ = stream.send("done", map[string]any{"cached": true})
				}
				return
			}
		}
	}
	switch {
	case chip == aichat.ChipFeedback && turns == 0:
		writeError(w, http.StatusUnprocessableEntity, "roleplay_empty", "Jawab dulu dalam roleplay sebelum minta nilai.")
		return
	case chip == aichat.ChipNone && turns >= aichat.RoleplayMaxTurns:
		writeError(w, http.StatusUnprocessableEntity, "roleplay_finished", "Roleplay ini sudah selesai. Minta nilai dari Sensei atau mulai sesi baru.")
		return
	case chip == aichat.ChipNone && turns == 0:
		// A new session: it must be today's, within today's sessions.
		if match[2] != aiDayID(now) {
			writeError(w, http.StatusUnprocessableEntity, "invalid_roleplay", "Sesi roleplay sudah kedaluwarsa. Mulai sesi baru.")
			return
		}
		used, limit, next, err := s.aiRoleplaySessionsToday(r, id, premium)
		if err != nil {
			log.Printf("ai roleplay sessions: %v", err)
			writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
			return
		}
		if used >= limit {
			s.writeAILocked(w, "ai_roleplay_locked", "Sesi roleplay gratis hari ini sudah dipakai. Tonton iklan singkat untuk satu sesi lagi.", unlock.KindAIRoleplay, next)
			return
		}
	}

	stream, err := newSSEStream(w)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "internal_error", "streaming tidak didukung")
		return
	}
	locale := aiLocale(r)
	request := aichat.CompletionRequest{
		Messages:    aichat.BuildRoleplayMessages(scenario, locale, style, history, chip, message),
		MaxTokens:   aichat.RoleplayMaxTokens,
		Temperature: 0.8,
	}
	ctx, cancel := context.WithTimeout(r.Context(), aiStreamTimeout)
	defer cancel()
	var (
		completion aichat.Completion
		feedback   aichat.RoleplayFeedback
	)
	if chip == aichat.ChipFeedback {
		request.JSON, request.MaxTokens, request.Temperature = true, aichat.RoleplayFeedbackMaxTokens, 0.3
		for attempt := 0; attempt < 2; attempt++ {
			completion, _, err = aichat.StreamWithRetry(ctx, s.ai.completer, request, func(string) error { return nil })
			if err != nil {
				break
			}
			if feedback, err = aichat.ParseRoleplayFeedback(completion.Text); err == nil {
				completion.Text = feedback.JSON()
				break
			}
		}
	} else {
		completion, _, err = aichat.StreamWithRetry(ctx, s.ai.completer, request, func(delta string) error {
			return stream.send("delta", map[string]string{"text": delta})
		})
	}
	if err == nil && strings.TrimSpace(completion.Text) == "" {
		err = errors.New("empty answer")
	}
	if err != nil {
		log.Printf("ai roleplay (%s): %v", key, err)
		_ = stream.send("error", map[string]string{"code": "ai_upstream_error", "message": "Jawaban gagal dibuat. Silakan coba lagi."})
		return
	}
	storeCtx, storeCancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
	defer storeCancel()
	if err := s.ai.repo.AppendMessages(storeCtx,
		aichat.Message{UserID: id, LessonKey: key, Role: aichat.RoleUser, Chip: string(chip), Content: message, Locale: locale},
		aichat.Message{
			UserID: id, LessonKey: key, Role: aichat.RoleAssistant, Chip: string(chip), Content: completion.Text, Locale: locale,
			PromptTokens: completion.Usage.PromptTokens, CacheHitTokens: completion.Usage.CacheHitTokens, CompletionTokens: completion.Usage.CompletionTokens,
		}); err != nil {
		log.Printf("ai roleplay store: %v", err)
	}
	if chip == aichat.ChipFeedback {
		_ = stream.send("feedback", map[string]any{"feedback": feedback})
	}
	_ = stream.send("done", map[string]any{"cached": false, "turnsLeft": max(0, aichat.RoleplayMaxTurns-turns-1)})
}
