package api

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"nihongo-master-backend/internal/aichat"
	"nihongo-master-backend/internal/domain"
	"nihongo-master-backend/internal/store"
	"nihongo-master-backend/internal/unlock"
)

// Sensei conversations outside lessons:
//   - "general:sensei" is the free chat in the Sensei tab;
//   - "exam:<attemptID>.<questionID>" explains one answer on a finished exam.
const (
	aiGeneralType = "general"
	aiGeneralID   = "sensei"
	aiExamType    = "exam"
)

var aiExamIDPattern = regexp.MustCompile(`^([A-Za-z0-9_-]{1,40})\.([A-Za-z0-9_-]{1,64})$`)

// maxExamContextRunes bounds one exam question's notes (reading passages can
// be long).
const maxExamContextRunes = 4000

// aiTargetValid checks a conversation reference without loading it.
func aiTargetValid(lessonType, lessonID string) bool {
	switch lessonType {
	case aiGeneralType:
		return lessonID == aiGeneralID
	case aiExamType:
		return aiExamIDPattern.MatchString(lessonID)
	case aiNewsType:
		return aiLessonIDPattern.MatchString(lessonID)
	case aiDictionaryType:
		return aiDictionarySlugValid(lessonID)
	case aiAnkiType:
		return aiAnkiIDPattern.MatchString(lessonID)
	case aiRoleplayType:
		match := aiRoleplayIDPattern.FindStringSubmatch(lessonID)
		if match == nil {
			return false
		}
		_, ok := aichat.RoleplayScenarioByID(match[1])
		return ok
	}
	return aiLessonTypes[lessonType] && aiLessonIDPattern.MatchString(lessonID)
}

// aiExamReview is one answered question of a finished exam, whatever its kind.
type aiExamReview struct {
	ExamTitle  string
	Number     int
	Section    string
	Passage    string
	Prompt     string
	Options    []domain.QuizOption
	Selected   string
	Correct    string
	Explained  string
	QuestionID string
}

// aiFinishedExam returns the reviews of the user's finished attempt, or
// store.ErrNotFound when it does not exist, is someone else's, or is still
// running (explaining answers mid-exam would allow cheating).
func (s *Server) aiFinishedExam(userID, attemptID string) ([]aiExamReview, error) {
	if session, err := s.store.SimulationSession(userID, attemptID); err == nil {
		if session.Result == nil {
			return nil, store.ErrNotFound
		}
		out := make([]aiExamReview, 0, len(session.Result.Reviews))
		for _, r := range session.Result.Reviews {
			out = append(out, aiExamReview{
				ExamTitle: session.Attempt.ExamID, Number: r.Question.Number, Section: r.Question.Section,
				Passage: r.Question.Passage, Prompt: r.Question.Prompt, Options: r.Question.Options,
				Selected: r.SelectedOptionID, Correct: r.CorrectOptionID, Explained: r.Explanation, QuestionID: r.Question.ID,
			})
		}
		return out, nil
	}
	session, err := s.store.DiagnosticSession(userID, attemptID)
	if err != nil {
		return nil, store.ErrNotFound
	}
	if session.Result == nil {
		return nil, store.ErrNotFound
	}
	out := make([]aiExamReview, 0, len(session.Result.Reviews))
	for i, r := range session.Result.Reviews {
		out = append(out, aiExamReview{
			ExamTitle: session.Attempt.ExamID, Number: i + 1, Section: r.Question.Section,
			Passage: r.Question.Passage, Prompt: r.Question.Prompt, Options: r.Question.Options,
			Selected: r.SelectedOptionID, Correct: r.CorrectOptionID, Explained: r.Explanation, QuestionID: r.Question.ID,
		})
	}
	return out, nil
}

// aiExamContext builds the notes for one exam question. CacheScope names the
// question and the chosen option, so everyone who picked the same option
// shares one explanation.
func (s *Server) aiExamContext(userID, lessonID string) (aichat.Lesson, error) {
	match := aiExamIDPattern.FindStringSubmatch(lessonID)
	if match == nil {
		return aichat.Lesson{}, store.ErrNotFound
	}
	reviews, err := s.aiFinishedExam(userID, match[1])
	if err != nil {
		return aichat.Lesson{}, err
	}
	for _, r := range reviews {
		if r.QuestionID != match[2] {
			continue
		}
		var b strings.Builder
		if r.Section != "" {
			fmt.Fprintf(&b, "Section: %s\n", r.Section)
		}
		if r.Passage != "" {
			fmt.Fprintf(&b, "Passage:\n%s\n", r.Passage)
		}
		fmt.Fprintf(&b, "Question: %s\nOptions:\n", r.Prompt)
		label := func(id string) string {
			for i, o := range r.Options {
				if o.ID == id {
					return fmt.Sprintf("%c) %s", 'A'+i, o.Text)
				}
			}
			return "(no answer)"
		}
		for i, o := range r.Options {
			fmt.Fprintf(&b, "%c) %s\n", 'A'+i, o.Text)
		}
		fmt.Fprintf(&b, "Correct answer: %s\nStudent's answer: %s\n", label(r.Correct), label(r.Selected))
		if r.Selected == "" {
			b.WriteString("The student left this question unanswered.\n")
		}
		if r.Explained != "" {
			fmt.Fprintf(&b, "Official explanation: %s\n", r.Explained)
		}
		selected := r.Selected
		if selected == "" {
			selected = "none"
		}
		return aichat.Lesson{
			Key:        aiExamType + ":" + lessonID,
			Type:       aiExamType,
			Title:      fmt.Sprintf("%s, question %d", r.ExamTitle, r.Number),
			Content:    trimToRunes(b.String(), maxExamContextRunes),
			CacheScope: "examq:" + r.ExamTitle + ":" + r.QuestionID + ":" + selected,
		}, nil
	}
	return aichat.Lesson{}, store.ErrNotFound
}

func trimToRunes(text string, limit int) string {
	runes := []rune(text)
	if len(runes) <= limit {
		return text
	}
	return string(runes[:limit]) + "…"
}

// aiConversationContext resolves any conversation reference to its context.
func (s *Server) aiConversationContext(ctx context.Context, userID, lessonType, lessonID, locale string) (aichat.Lesson, error) {
	switch lessonType {
	case aiNewsType:
		return s.aiNewsContext(ctx, lessonID)
	case aiDictionaryType:
		return s.aiDictionaryContext(ctx, lessonID)
	case aiAnkiType:
		return s.aiAnkiContext(lessonID)
	case aiGeneralType:
		return aichat.Lesson{Key: aiGeneralType + ":" + aiGeneralID, Type: aiGeneralType, Title: "Sensei"}, nil
	case aiExamType:
		return s.aiExamContext(userID, lessonID)
	}
	return s.aiLessonContext(userID, lessonType, lessonID, locale)
}

// aiTargetAccess validates a reference and applies the access rules of what
// it points to. It writes the error response and returns false on refusal.
func (s *Server) aiTargetAccess(w http.ResponseWriter, r *http.Request, lessonType, lessonID string) bool {
	if !aiTargetValid(lessonType, lessonID) {
		writeError(w, http.StatusUnprocessableEntity, "invalid_lesson", "jenis atau ID pelajaran tidak valid")
		return false
	}
	switch lessonType {
	case aiGeneralType:
		return true
	case aiExamType:
		match := aiExamIDPattern.FindStringSubmatch(lessonID)
		if _, err := s.aiFinishedExam(userID(r), match[1]); err != nil {
			writeError(w, http.StatusNotFound, "not_found", "Hasil ujian tidak ditemukan atau ujian belum selesai.")
			return false
		}
		return true
	case aiNewsType, aiDictionaryType, aiAnkiType:
		return s.aiContentAccess(w, r, lessonType, lessonID)
	case aiRoleplayType:
		return true
	}
	return s.aiLessonAccess(w, r, lessonType, lessonID)
}

// aiChipAllowed limits quick actions to the contexts they make sense in.
func aiChipAllowed(lessonType string, chip aichat.Chip) bool {
	switch lessonType {
	case aiGeneralType:
		return chip == aichat.ChipNone || chip == aichat.ChipCorrect
	case aiExamType:
		return chip == aichat.ChipNone || chip == aichat.ChipWhy
	case aiNewsType:
		return chip == aichat.ChipNone || chip == aichat.ChipPhrase
	case aiDictionaryType:
		return chip == aichat.ChipNone || chip == aichat.ChipWord
	case aiAnkiType:
		return chip == aichat.ChipNone || chip == aichat.ChipMnemonic || chip == aichat.ChipExamples
	case aiRoleplayType:
		// Roleplay turns go through /v1/ai/roleplay/chat.
		return false
	}
	return chip != aichat.ChipWhy && chip != aichat.ChipWord && chip != aichat.ChipMnemonic
}

// aiStyleDayID is the unlock ID that opens style for the WIB day of now.
func aiStyleDayID(style aichat.Style, now time.Time) string {
	return strings.ReplaceAll(string(style), "_", "-") + "-" + aichat.QuotaDay(now)[:4] + aichat.QuotaDay(now)[5:7] + aichat.QuotaDay(now)[8:10]
}

// aiStyleAllowed reports whether the account may use style right now.
func (s *Server) aiStyleAllowed(r *http.Request, id string, style aichat.Style, premium bool) bool {
	if !style.Locked() || premium {
		return true
	}
	key, ok := unlock.Key(unlock.KindAIStyle, aiStyleDayID(style, s.ai.now()))
	return ok && s.unlocks != nil && s.unlocks.svc.Allowed(r.Context(), id, key)
}

// aiExamExplainGate decides whether the account may get an AI explanation
// for this question. Re-opening a question already explained is always
// allowed. It returns the unlock ID to offer when the batch is used up.
func (s *Server) aiExamExplainGate(r *http.Request, id, lessonKey string, premium bool) (allowed bool, offerID string, err error) {
	if premium {
		return true, "", nil
	}
	attemptID, _, _ := strings.Cut(strings.TrimPrefix(lessonKey, aiExamType+":"), ".")
	prefix := aiExamType + ":" + attemptID + "."
	done, err := s.ai.repo.AnsweredKeys(r.Context(), id, prefix, aichat.ChipWhy)
	if err != nil {
		return false, "", err
	}
	for _, key := range done {
		if key == lessonKey {
			return true, "", nil
		}
	}
	cfg := s.ai.config.Get()
	limit := cfg.ExamExplainFree
	batch := 1
	for ; s.unlocks != nil; batch++ {
		key, ok := unlock.Key(unlock.KindExamExplain, fmt.Sprintf("%s-b%d", attemptID, batch))
		if !ok || !s.unlocks.svc.Allowed(r.Context(), id, key) {
			break
		}
		limit += cfg.ExamExplainPerAd
	}
	if len(done) < limit {
		return true, "", nil
	}
	return false, fmt.Sprintf("%s-b%d", attemptID, batch), nil
}

// aiExamExplainLocked reports whether an exam-explain unlock ID names a
// finished attempt of this account whose previous batches are used up.
func (s *Server) aiExamExplainLocked(r *http.Request, itemID string) bool {
	i := strings.LastIndex(itemID, "-b")
	if i <= 0 {
		return false
	}
	batch, err := strconv.Atoi(itemID[i+2:])
	if err != nil || batch < 1 || batch > 200 {
		return false
	}
	_, err = s.aiFinishedExam(userID(r), itemID[:i])
	return err == nil
}

// aiStyleLocked reports whether an ai-style unlock ID names a locked style
// for today (WIB). Yesterday's IDs are refused so ads open the current day.
func (s *Server) aiStyleLocked(itemID string) bool {
	for _, style := range aichat.Styles {
		if style.Locked() && itemID == aiStyleDayID(style, s.ai.now()) {
			return true
		}
	}
	return false
}

// aiLearnerProfile is the short student summary for personal answers.
func (s *Server) aiLearnerProfile(id string) *aichat.LearnerProfile {
	p := s.store.Profile(id)
	return &aichat.LearnerProfile{Target: p.Target, Level: p.Level, StreakDays: p.StreakDays}
}

type aiConversationSummary struct {
	LessonType string    `json:"lessonType"`
	LessonID   string    `json:"lessonId"`
	Preview    string    `json:"preview"`
	Role       string    `json:"role"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

// aiConversations lists the account's recent conversations from every place.
func (s *Server) aiConversations(w http.ResponseWriter, r *http.Request) {
	items, err := s.ai.repo.Conversations(r.Context(), userID(r), 50)
	if err != nil {
		log.Printf("ai conversations: %v", err)
		writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
		return
	}
	out := make([]aiConversationSummary, 0, len(items))
	for _, c := range items {
		lessonType, lessonID, ok := strings.Cut(c.LessonKey, ":")
		if !ok || lessonType == aiDailyType {
			continue
		}
		out = append(out, aiConversationSummary{LessonType: lessonType, LessonID: lessonID, Preview: c.Preview, Role: c.Role, UpdatedAt: c.UpdatedAt})
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeData(w, http.StatusOK, map[string]any{"conversations": out})
}

type aiStatsDay struct {
	aichat.DayStat
	CostUSD float64 `json:"costUsd"`
}

// aiAdminStats reports AI usage, estimated cost and estimated ad revenue
// per day, so the admin can check that ads cover the AI bill.
func (s *Server) aiAdminStats(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if !s.aiAdminAuthorized(r) {
		writeError(w, http.StatusUnauthorized, "unauthorized", "Kunci admin salah atau belum diatur di server.")
		return
	}
	days := 14
	if raw := r.URL.Query().Get("days"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 30 {
			writeError(w, http.StatusUnprocessableEntity, "invalid_days", "Jumlah hari harus 1 sampai 30.")
			return
		}
		days = n
	}
	now := s.ai.now()
	since := now.AddDate(0, 0, -(days - 1))
	since = time.Date(since.Year(), since.Month(), since.Day(), 0, 0, 0, 0, since.Location())
	stats, err := s.ai.repo.Stats(r.Context(), since)
	if err != nil {
		log.Printf("ai stats: %v", err)
		writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
		return
	}
	cfg := s.ai.config.Get()
	out := make([]aiStatsDay, 0, len(stats))
	adsByDay := map[string]int{}
	for _, st := range stats {
		if st.Source == aichat.AdsSource {
			adsByDay[st.Day] += st.AdsWatched
			continue
		}
		out = append(out, aiStatsDay{DayStat: st, CostUSD: cfg.Cost(st)})
	}
	// Exam explanations and styles are opened with SSV-verified unlock ads.
	if s.unlocks != nil {
		if report, err := s.unlocks.svc.Stats(r.Context(), days); err == nil {
			for _, d := range report.Days {
				if d.Group == unlock.GroupAI {
					adsByDay[d.Day] += d.Verified
				}
			}
		} else {
			log.Printf("ai stats unlocks: %v", err)
		}
	}
	type adDay struct {
		Day        string  `json:"day"`
		Ads        int     `json:"ads"`
		RevenueUSD float64 `json:"revenueUsd"`
	}
	ads := make([]adDay, 0, len(adsByDay))
	for day, n := range adsByDay {
		ads = append(ads, adDay{Day: day, Ads: n, RevenueUSD: float64(n) * cfg.RewardedECPM / 1000})
	}
	writeData(w, http.StatusOK, map[string]any{
		"since": aichat.QuotaDay(since), "days": out, "ads": ads,
		"prices": map[string]float64{
			"inputMissPerM": cfg.PriceInputMissPerM, "inputHitPerM": cfg.PriceInputHitPerM,
			"outputPerM": cfg.PriceOutputPerM, "rewardedEcpm": cfg.RewardedECPM,
		},
	})
}

// aiQuota tells the Sensei tab how many messages are left today.
func (s *Server) aiQuota(w http.ResponseWriter, r *http.Request) {
	id := userID(r)
	cfg := s.ai.config.Get()
	premium := s.aiIsPremium(r, id)
	usage, err := s.ai.repo.Usage(r.Context(), id, aichat.QuotaDay(s.ai.now()))
	if err != nil {
		log.Printf("ai quota: %v", err)
		writeError(w, http.StatusInternalServerError, "internal_error", "unexpected server error")
		return
	}
	limit, used := cfg.FreePerDay, usage.FreeUsed
	if premium {
		limit, used = cfg.PremiumPerDay, usage.PremiumUsed
	}
	left := max(0, limit-used) + max(0, usage.AdGranted-usage.AdUsed)
	w.Header().Set("Cache-Control", "private, no-store")
	writeData(w, http.StatusOK, map[string]any{
		"enabled": cfg.Enabled && s.ai.completer != nil, "premium": premium,
		"left": left, "dailyLimit": limit, "messagesPerAd": map[bool]int{true: cfg.LifetimeAdBonus, false: 1}[premium],
		"examExplainFree": cfg.ExamExplainFree, "examExplainPerAd": cfg.ExamExplainPerAd,
	})
}
