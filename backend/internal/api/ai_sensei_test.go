package api_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"nihongo-master-backend/internal/aichat"
	"nihongo-master-backend/internal/anki"
	"nihongo-master-backend/internal/api"
)

func (e *aiTestEnv) chatTo(lessonType, lessonID, chip, message, style string) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{"lessonType": lessonType, "lessonId": lessonID, "chip": chip, "message": message, "style": style})
	return e.do(http.MethodPost, "/v1/ai/chat", string(body))
}

// finishedDiagnostic starts and completes the N5 diagnostic for the test
// account and returns its attempt ID and question IDs.
func (e *aiTestEnv) finishedDiagnostic(t *testing.T) (string, []string) {
	t.Helper()
	attempt, err := e.memory.StartExam(e.userID, "jlpt-n5-diagnostic")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.memory.CompleteDiagnostic(e.userID, attempt.ID); err != nil {
		t.Fatal(err)
	}
	session, err := e.memory.DiagnosticSession(e.userID, attempt.ID)
	if err != nil || session.Result == nil {
		t.Fatalf("diagnostic not finished: %v", err)
	}
	ids := make([]string, 0, len(session.Result.Reviews))
	for _, r := range session.Result.Reviews {
		ids = append(ids, r.Question.ID)
	}
	return attempt.ID, ids
}

func TestAICachedAnswersDoNotUseTheDailyQuota(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 2; c.PerMinute = 60 })
	if r := e.chat("summary", ""); r.Code != http.StatusOK {
		t.Fatalf("first summary: %d %s", r.Code, r.Body.String())
	}
	for i := 0; i < 5; i++ {
		if _, done := answerOf(t, e.chat("summary", "")); done["cached"] != true {
			t.Fatalf("summary %d should come from the cache", i+2)
		}
	}
	if r := e.chat("", "pertanyaan"); r.Code != http.StatusOK {
		t.Fatalf("the second free message must still be available: %d %s", r.Code, r.Body.String())
	}
	if code := errorCode(t, e.chat("", "lagi")); code != "ai_daily_limit" {
		t.Fatalf("quota after 2 generated answers = %q", code)
	}
}

func TestAIGeneralChatHasNoLessonButKnowsTheStudent(t *testing.T) {
	e := newAITestEnv(t, false)
	if r := e.chatTo("general", "sensei", "", "Apa beda は dan が?", ""); r.Code != http.StatusOK {
		t.Fatalf("general chat: %d %s", r.Code, r.Body.String())
	}
	system := e.completer.last().Messages[0].Content
	if !strings.Contains(system, "Sensei tab") || strings.Contains(system, "<lesson") {
		t.Fatalf("general chat must not carry lesson notes:\n%s", system)
	}
	if !strings.Contains(system, "STUDENT PROFILE") {
		t.Fatalf("personal answers should include the learner profile:\n%s", system)
	}
	if code := errorCode(t, e.chatTo("general", "sensei", "summary", "", "")); code != "invalid_chip" {
		t.Fatalf("lesson chips in the general chat = %q", code)
	}
	if code := errorCode(t, e.chatTo("general", "other", "", "hai", "")); code != "invalid_lesson" {
		t.Fatalf("unknown general conversation = %q", code)
	}
	list := e.do(http.MethodGet, "/v1/ai/conversations", "")
	if list.Code != http.StatusOK || !strings.Contains(list.Body.String(), `"lessonType":"general"`) {
		t.Fatalf("history list: %d %s", list.Code, list.Body.String())
	}
}

func TestAIStylesChangeTheToneAndLockedOnesNeedLifetime(t *testing.T) {
	e := newAITestEnv(t, false)
	if r := e.chatTo("general", "sensei", "", "hai", "casual"); r.Code != http.StatusOK {
		t.Fatalf("casual: %d %s", r.Code, r.Body.String())
	}
	if !strings.Contains(e.completer.last().Messages[0].Content, "TONE: relaxed") {
		t.Fatal("the casual style must reach the system prompt")
	}
	if code := errorCode(t, e.chatTo("general", "sensei", "", "hai", "roast")); code != "ai_style_locked" {
		t.Fatalf("roast for a free account = %q", code)
	}
	if code := errorCode(t, e.chatTo("general", "sensei", "", "hai", "pirate")); code != "invalid_style" {
		t.Fatalf("unknown style = %q", code)
	}
	e.makeLifetime(t)
	if r := e.chatTo("general", "sensei", "", "hai", "roast"); r.Code != http.StatusOK {
		t.Fatalf("roast for Lifetime: %d %s", r.Code, r.Body.String())
	}
	if !strings.Contains(e.completer.last().Messages[0].Content, "playful roast") {
		t.Fatal("the roast style must reach the system prompt")
	}
}

func TestAIStylesAreCachedSeparately(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.PerMinute = 60 })
	answerOf(t, e.chatTo("grammar", e.free, "summary", "", "formal"))
	answerOf(t, e.chatTo("grammar", e.free, "summary", "", "casual"))
	if e.completer.calls() != 2 {
		t.Fatalf("each style needs its own answer, calls = %d", e.completer.calls())
	}
	if _, done := answerOf(t, e.chatTo("grammar", e.free, "summary", "", "casual")); done["cached"] != true {
		t.Fatal("the same style must reuse its cached answer")
	}
}

func TestAIExamExplanationsAfterTheExamWithAnAdEveryBatch(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 0; c.PerMinute = 60 })
	attempt, questions := e.finishedDiagnostic(t)
	if len(questions) < 6 {
		t.Fatalf("need at least 6 questions, got %d", len(questions))
	}
	for i := 0; i < 4; i++ {
		r := e.chatTo("exam", attempt+"."+questions[i], "why", "", "")
		if r.Code != http.StatusOK {
			t.Fatalf("explanation %d: %d %s", i+1, r.Code, r.Body.String())
		}
	}
	if !strings.Contains(e.completer.last().Messages[0].Content, "Student's answer") {
		t.Fatal("the exam context must include the student's answer")
	}
	if code := errorCode(t, e.chatTo("exam", attempt+"."+questions[4], "why", "", "")); code != "ai_explain_locked" {
		t.Fatalf("the 5th explanation for a free account = %q", code)
	}
	if r := e.chatTo("exam", attempt+"."+questions[0], "why", "", ""); r.Code != http.StatusOK {
		t.Fatalf("re-opening an explained question must stay free: %d %s", r.Code, r.Body.String())
	}
	if code := errorCode(t, e.chatTo("exam", attempt+"."+questions[0], "summary", "", "")); code != "invalid_chip" {
		t.Fatalf("lesson chips on an exam question = %q", code)
	}
	if code := errorCode(t, e.chatTo("exam", "diagnostic-999."+questions[0], "why", "", "")); code != "not_found" {
		t.Fatalf("someone else's or a missing attempt = %q", code)
	}
	e.makeLifetime(t)
	if r := e.chatTo("exam", attempt+"."+questions[5], "why", "", ""); r.Code != http.StatusOK {
		t.Fatalf("Lifetime has no explanation limit: %d %s", r.Code, r.Body.String())
	}
}

func TestAIRetriesOnceBeforeTheFirstToken(t *testing.T) {
	e := newAITestEnv(t, false)
	e.completer.failFirst = 1
	answer, _ := answerOf(t, e.chatTo("general", "sensei", "", "hai", ""))
	if answer == "" || e.completer.calls() != 2 {
		t.Fatalf("one transient failure should be retried: answer=%q calls=%d", answer, e.completer.calls())
	}
}

func TestAIAdminStatsReportCostPerSource(t *testing.T) {
	e := newAITestEnv(t, false)
	e.chatTo("general", "sensei", "", "hai", "")
	request := httptest.NewRequest(http.MethodGet, "/v1/admin/ai-stats?days=7", nil)
	request.Header.Set("Authorization", "Bearer ai-token")
	response := httptest.NewRecorder()
	e.handler.ServeHTTP(response, request)
	if response.Code != http.StatusOK {
		t.Fatalf("stats: %d %s", response.Code, response.Body.String())
	}
	var payload struct {
		Data struct {
			Days []struct {
				Source  string  `json:"source"`
				Answers int     `json:"answers"`
				CostUSD float64 `json:"costUsd"`
			} `json:"days"`
		} `json:"data"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if len(payload.Data.Days) != 1 || payload.Data.Days[0].Source != "general" || payload.Data.Days[0].Answers != 1 || payload.Data.Days[0].CostUSD <= 0 {
		t.Fatalf("stats days = %+v", payload.Data.Days)
	}
	unauthorized := httptest.NewRecorder()
	e.handler.ServeHTTP(unauthorized, httptest.NewRequest(http.MethodGet, "/v1/admin/ai-stats", nil))
	if unauthorized.Code != http.StatusUnauthorized {
		t.Fatalf("stats without a token = %d", unauthorized.Code)
	}
}

func TestAIQuotaShowsMessagesLeftToday(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 3 })
	e.chatTo("general", "sensei", "", "hai", "")
	r := e.do(http.MethodGet, "/v1/ai/quota", "")
	if r.Code != http.StatusOK || !strings.Contains(r.Body.String(), `"left":2`) || !strings.Contains(r.Body.String(), `"premium":false`) {
		t.Fatalf("quota: %d %s", r.Code, r.Body.String())
	}
}

func TestAIExamExplanationAdOpensTheNextBatchAndStylesOpenForToday(t *testing.T) {
	completer := &fakeCompleter{}
	e := newUnlockEnvWith(t, "", func(s *api.Server) {
		config, _ := aichat.LoadConfigStore("")
		cfg := config.Get()
		cfg.PerMinute = 60
		_ = config.Set(cfg)
		s.ConfigureAIChat(aichat.NewMemoryRepository(), config, completer, "ai-token")
	})
	attempt, err := e.memory.StartExam(e.userID, "jlpt-n5-diagnostic")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.memory.CompleteDiagnostic(e.userID, attempt.ID); err != nil {
		t.Fatal(err)
	}
	session, _ := e.memory.DiagnosticSession(e.userID, attempt.ID)
	ask := func(i int, style string) *httptest.ResponseRecorder {
		body, _ := json.Marshal(map[string]string{"lessonType": "exam", "lessonId": attempt.ID + "." + session.Result.Reviews[i].Question.ID, "chip": "why", "style": style})
		return e.do(http.MethodPost, "/v1/ai/chat", string(body))
	}
	for i := 0; i < 4; i++ {
		if r := ask(i, ""); r.Code != http.StatusOK {
			t.Fatalf("explanation %d: %d %s", i+1, r.Code, r.Body.String())
		}
	}
	locked := e.errorBody(t, ask(4, ""), http.StatusPaymentRequired)
	offer, _ := locked["unlock"].(map[string]any)
	if locked["code"] != "ai_explain_locked" || offer["kind"] != "exam-explain" || offer["itemId"] != attempt.ID+"-b1" {
		t.Fatalf("locked = %v", locked)
	}
	item := `{"kind":"exam-explain","itemId":"` + attempt.ID + `-b1"}`
	intent := e.data(t, e.do(http.MethodPost, "/v1/unlocks/intents", item), http.StatusOK)
	nonce, _ := intent["nonce"].(string)
	if r := e.callback(e.userID, nonce, "tx-explain"); r.Code != http.StatusOK {
		t.Fatalf("callback: %d %s", r.Code, r.Body.String())
	}
	e.data(t, e.do(http.MethodPost, "/v1/unlocks/claim", `{"nonce":"`+nonce+`"}`), http.StatusOK)
	for i := 4; i < 9; i++ {
		if r := ask(i, ""); r.Code != http.StatusOK {
			t.Fatalf("explanation %d after the ad: %d %s", i+1, r.Code, r.Body.String())
		}
	}
	if code := e.errorBody(t, ask(9, ""), http.StatusPaymentRequired)["code"]; code != "ai_explain_locked" {
		t.Fatalf("after the opened batch = %v", code)
	}
	if code := e.errorBody(t, e.do(http.MethodPost, "/v1/unlocks/intents", `{"kind":"exam-explain","itemId":"diagnostic-999-b1"}`), http.StatusUnprocessableEntity)["code"]; code != "not_locked" {
		t.Fatalf("someone else's attempt = %v", code)
	}

	styleLocked := e.errorBody(t, ask(0, "roast"), http.StatusPaymentRequired)
	styleOffer, _ := styleLocked["unlock"].(map[string]any)
	if styleLocked["code"] != "ai_style_locked" || styleOffer["kind"] != "ai-style" {
		t.Fatalf("style locked = %v", styleLocked)
	}
	styleItem := `{"kind":"ai-style","itemId":"` + styleOffer["itemId"].(string) + `"}`
	if code := e.errorBody(t, e.do(http.MethodPost, "/v1/unlocks/fallback", styleItem), http.StatusForbidden)["code"]; code != "style_no_fallback" {
		t.Fatalf("style without an ad = %v", code)
	}
	styleIntent := e.data(t, e.do(http.MethodPost, "/v1/unlocks/intents", styleItem), http.StatusOK)
	styleNonce, _ := styleIntent["nonce"].(string)
	e.callback(e.userID, styleNonce, "tx-style")
	e.data(t, e.do(http.MethodPost, "/v1/unlocks/claim", `{"nonce":"`+styleNonce+`"}`), http.StatusOK)
	if r := ask(0, "roast"); r.Code != http.StatusOK {
		t.Fatalf("roast after the ad: %d %s", r.Code, r.Body.String())
	}
	if code := e.errorBody(t, e.do(http.MethodPost, "/v1/unlocks/intents", `{"kind":"ai-style","itemId":"roast-20200101"}`), http.StatusUnprocessableEntity)["code"]; code != "not_locked" {
		t.Fatalf("a past day's style = %v", code)
	}
}

func TestAIInteractiveQuizIsValidatedJSON(t *testing.T) {
	e := newAITestEnv(t, false)
	e.completer.answer = `{"questions":[` +
		`{"question":"A?","options":["は","が","を","に"],"answer":1,"explanation":"x"},` +
		`{"question":"B?","options":["1","2","3","4"],"answer":0,"explanation":"y"},` +
		`{"question":"C?","options":["1","2","3","4"],"answer":3,"explanation":"z"}]}`
	body, _ := json.Marshal(map[string]string{"lessonType": "grammar", "lessonId": e.free, "chip": "quiz", "format": "interactive"})
	r := e.do(http.MethodPost, "/v1/ai/chat", string(body))
	events := parseSSE(t, r.Body.Bytes())
	var quizEvent map[string]any
	for _, ev := range events {
		if ev.Name == "delta" {
			t.Fatal("an interactive quiz must not stream raw JSON as text")
		}
		if ev.Name == "quiz" {
			quizEvent = ev.Data
		}
	}
	quiz, _ := quizEvent["quiz"].(map[string]any)
	if questions, _ := quiz["questions"].([]any); len(questions) != 3 {
		t.Fatalf("quiz event = %v", quizEvent)
	}
	last := e.completer.last()
	if !strings.Contains(last.Messages[len(last.Messages)-1].Content, "json") || !last.JSON {
		t.Fatal("the request must ask DeepSeek for json output")
	}

	e.completer.answer = "bukan json"
	before := e.completer.calls()
	r = e.do(http.MethodPost, "/v1/ai/chat", string(body))
	if e.completer.calls()-before != 2 {
		t.Fatalf("an invalid quiz should be asked for once more, calls = %d", e.completer.calls()-before)
	}
	if !strings.Contains(r.Body.String(), "event: error") {
		t.Fatalf("an invalid quiz must end in an error: %s", r.Body.String())
	}

	old, _ := json.Marshal(map[string]string{"lessonType": "grammar", "lessonId": e.free, "chip": "quiz"})
	e.completer.answer = "1. Soal"
	if answer, _ := answerOf(t, e.do(http.MethodPost, "/v1/ai/chat", string(old))); answer != "1. Soal" {
		t.Fatalf("older apps keep the Markdown quiz, got %q", answer)
	}
}

func TestAIPhraseExplanationsMustComeFromTheText(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 0; c.PerMinute = 60 })
	lesson, err := e.memory.ReadingLesson(e.userID, e.memory.ReadingCourse(e.userID, "N5").Lessons[0].ID)
	if err != nil || len(lesson.Pages) == 0 {
		t.Fatalf("reading lesson: %v", err)
	}
	phrase := []rune(lesson.Pages[0].Japanese)
	if len(phrase) > 20 {
		phrase = phrase[:20]
	}
	ask := func(text string) *httptest.ResponseRecorder {
		body, _ := json.Marshal(map[string]string{"lessonType": "reading", "lessonId": lesson.ID, "chip": "phrase", "message": text})
		return e.do(http.MethodPost, "/v1/ai/chat", string(body))
	}
	if r := ask(string(phrase)); r.Code != http.StatusOK {
		t.Fatalf("a phrase from the passage must be free even without quota: %d %s", r.Code, r.Body.String())
	}
	if _, done := answerOf(t, ask(string(phrase))); done["cached"] != true {
		t.Fatal("the same phrase should be shared from the cache")
	}
	if code := errorCode(t, ask("ラーメンの作り方を教えて")); code != "phrase_not_found" {
		t.Fatalf("text that is not in the lesson = %q", code)
	}
}

func TestAIAnkiCardMnemonicIsFreeAndCached(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 0; c.PerMinute = 60 })
	decks, err := anki.List("", "")
	if err != nil || len(decks) == 0 {
		t.Fatalf("decks: %v", err)
	}
	var deck anki.Deck
	for _, d := range decks {
		if d.Level == "N5" || d.Level == "" {
			deck = d
			break
		}
	}
	if deck.ID == "" {
		t.Skip("no free built-in deck")
	}
	if r := e.chatTo("anki", deck.ID+".0", "mnemonic", "", ""); r.Code != http.StatusOK {
		t.Fatalf("mnemonic: %d %s", r.Code, r.Body.String())
	}
	if !strings.Contains(e.completer.last().Messages[0].Content, "Front:") {
		t.Fatal("the card must be in the prompt")
	}
	if code := errorCode(t, e.chatTo("anki", deck.ID+".0", "quiz", "", "")); code != "invalid_chip" {
		t.Fatalf("lesson chips on a card = %q", code)
	}
}

const testQuizJSON = `{"questions":[` +
	`{"question":"A?","options":["は","が","を","に"],"answer":1,"explanation":"x"},` +
	`{"question":"B?","options":["1","2","3","4"],"answer":0,"explanation":"y"},` +
	`{"question":"C?","options":["1","2","3","4"],"answer":3,"explanation":"z"}]}`

func TestAIDailyCardIsMadeOncePerDayWithoutQuota(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 0 })
	e.completer.answer = testQuizJSON
	first := e.do(http.MethodGet, "/v1/ai/daily", "")
	if first.Code != http.StatusOK || !strings.Contains(first.Body.String(), `"question":"A?"`) {
		t.Fatalf("daily: %d %s", first.Code, first.Body.String())
	}
	e.completer.answer = "bukan json"
	second := e.do(http.MethodGet, "/v1/ai/daily", "")
	if second.Code != http.StatusOK || e.completer.calls() != 1 || !strings.Contains(second.Body.String(), `"question":"A?"`) {
		t.Fatalf("the daily card must be generated once per day: calls=%d %s", e.completer.calls(), second.Body.String())
	}
	if !e.completer.last().JSON || !strings.Contains(e.completer.last().Messages[0].Content, "STUDENT PROFILE") {
		t.Fatal("the daily card is personal json")
	}
	if list := e.do(http.MethodGet, "/v1/ai/conversations", ""); strings.Contains(list.Body.String(), `"daily"`) {
		t.Fatalf("the daily card is not a conversation: %s", list.Body.String())
	}
}

func TestAIRoleplaySessionTurnsAndFeedback(t *testing.T) {
	e := newAITestEnv(t, false)
	e.setConfig(t, func(c *aichat.Config) { c.FreePerDay = 0; c.PerMinute = 60; c.RoleplayFreePerDay = 1 })
	today := strings.ReplaceAll(aichat.QuotaDay(time.Now()), "-", "")
	say := func(session, chip, message string) *httptest.ResponseRecorder {
		body, _ := json.Marshal(map[string]string{"scenarioId": "late-report", "sessionId": session, "chip": chip, "message": message})
		return e.do(http.MethodPost, "/v1/ai/roleplay/chat", string(body))
	}
	session := today + "abcd"
	if code := errorCode(t, say(session, "feedback", "")); code != "roleplay_empty" {
		t.Fatalf("feedback before any line = %q", code)
	}
	for i := 0; i < aichat.RoleplayMaxTurns; i++ {
		if r := say(session, "", "すみません、遅れます。"); r.Code != http.StatusOK {
			t.Fatalf("turn %d: %d %s", i+1, r.Code, r.Body.String())
		}
	}
	system := e.completer.last().Messages[0].Content
	if !strings.Contains(system, "Atasan") || !strings.Contains(system, "もしもし") {
		t.Fatalf("the scenario must be in the prompt:\n%s", system)
	}
	if code := errorCode(t, say(session, "", "もう一つ")); code != "roleplay_finished" {
		t.Fatalf("a 9th line = %q", code)
	}
	e.completer.answer = `{"score":72,"summary":"Bagus, sopan.","corrections":[{"said":"遅れます","better":"遅れてしまいます","why":"lebih sopan"}],"phrases":[{"japanese":"申し訳ありません","reading":"もうしわけありません","meaning":"mohon maaf"}]}`
	r := say(session, "feedback", "")
	if !strings.Contains(r.Body.String(), "event: feedback") || !strings.Contains(r.Body.String(), `"score":72`) {
		t.Fatalf("feedback: %s", r.Body.String())
	}
	calls := e.completer.calls()
	if again := say(session, "feedback", ""); !strings.Contains(again.Body.String(), `"score":72`) || e.completer.calls() != calls {
		t.Fatal("asking for the feedback again must reuse the stored card")
	}
	if code := errorCode(t, say(today+"efgh", "", "こんにちは")); code != "ai_roleplay_locked" {
		t.Fatalf("a second session for a free account = %q", code)
	}
	if code := errorCode(t, say("20200101zzzz", "", "こんにちは")); code != "invalid_roleplay" {
		t.Fatalf("a session from another day = %q", code)
	}
	list := e.do(http.MethodGet, "/v1/ai/roleplay/scenarios?sector=nursing-care", "")
	if list.Code != http.StatusOK || !strings.Contains(list.Body.String(), `"kaigo-meal"`) || !strings.Contains(list.Body.String(), `"sessionsLeft":0`) {
		t.Fatalf("scenarios: %d %s", list.Code, list.Body.String())
	}
	if code := errorCode(t, e.chatTo("roleplay", "late-report."+session, "", "hai", "")); code != "invalid_chip" {
		t.Fatalf("roleplay through the lesson chat = %q", code)
	}
}
