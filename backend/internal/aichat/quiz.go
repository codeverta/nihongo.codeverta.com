package aichat

import (
	"encoding/json"
	"errors"
	"strings"
	"unicode/utf8"
)

// Quiz is the structured form of the quiz chip, rendered by the app as
// tappable questions with a score instead of Markdown text.
type Quiz struct {
	Questions []QuizQuestion `json:"questions"`
}

type QuizQuestion struct {
	Question    string   `json:"question"`
	Options     []string `json:"options"`
	Answer      int      `json:"answer"` // index into Options
	Explanation string   `json:"explanation"`
}

// QuizMaxTokens bounds the JSON quiz; JSON costs more tokens than Markdown.
const QuizMaxTokens = 900

var errBadQuiz = errors.New("ai: invalid quiz json")

// ParseQuiz validates a model answer and returns the quiz in canonical form.
// Anything off (wrong shape, missing options, answer out of range, absurd
// lengths) is rejected so the app never renders a broken quiz.
func ParseQuiz(text string) (Quiz, error) {
	text = strings.TrimSpace(text)
	// Tolerate a Markdown code fence around the JSON.
	text = strings.TrimPrefix(text, "```json")
	text = strings.TrimPrefix(text, "```")
	text = strings.TrimSuffix(strings.TrimSpace(text), "```")
	var quiz Quiz
	if err := json.Unmarshal([]byte(text), &quiz); err != nil {
		return Quiz{}, errBadQuiz
	}
	if len(quiz.Questions) < 3 || len(quiz.Questions) > 7 {
		return Quiz{}, errBadQuiz
	}
	for i := range quiz.Questions {
		q := &quiz.Questions[i]
		q.Question = strings.TrimSpace(q.Question)
		q.Explanation = strings.TrimSpace(q.Explanation)
		if q.Question == "" || utf8.RuneCountInString(q.Question) > 300 || utf8.RuneCountInString(q.Explanation) > 400 {
			return Quiz{}, errBadQuiz
		}
		if len(q.Options) < 2 || len(q.Options) > 5 || q.Answer < 0 || q.Answer >= len(q.Options) {
			return Quiz{}, errBadQuiz
		}
		for j, option := range q.Options {
			option = strings.TrimSpace(option)
			if option == "" || utf8.RuneCountInString(option) > 120 {
				return Quiz{}, errBadQuiz
			}
			q.Options[j] = option
		}
	}
	return quiz, nil
}

// JSON is the canonical stored form of the quiz.
func (q Quiz) JSON() string {
	data, _ := json.Marshal(q)
	return string(data)
}

// quizInstructions replace the Markdown quiz instructions when the app asks
// for an interactive quiz. DeepSeek's JSON mode requires the word "json".
var quizInstructions = map[string]string{
	"id": `Buat kuis 5 soal pilihan ganda tentang pelajaran ini. Jawab HANYA dengan json berbentuk {"questions":[{"question":"...","options":["...","...","...","..."],"answer":0,"explanation":"..."}]}. "answer" adalah indeks opsi yang benar (0–3). Tulis soal dan penjelasan dalam bahasa Indonesia; kata atau kalimat Jepang boleh di soal dan opsi. Penjelasan maksimal 20 kata. Variasikan posisi jawaban benar.`,
	"en": `Create a 5-question multiple-choice quiz about this lesson. Answer ONLY with json shaped like {"questions":[{"question":"...","options":["...","...","...","..."],"answer":0,"explanation":"..."}]}. "answer" is the index of the correct option (0–3). Write questions and explanations in English; Japanese words or sentences may appear in questions and options. Explanations at most 20 words. Vary the position of the correct answer.`,
}

// QuizInstruction is the user turn for an interactive quiz.
func QuizInstruction(locale string) string {
	if text, ok := quizInstructions[locale]; ok {
		return text
	}
	return quizInstructions["id"]
}

// ChipDaily marks the stored daily challenge. It is not a chat quick action:
// the daily card has its own endpoint.
const ChipDaily Chip = "daily"

var dailyInstructions = map[string]string{
	"id": `Buat "tantangan harian" untuk siswa ini: 3 soal pilihan ganda singkat yang cocok dengan target JLPT-nya (jika tidak diketahui, N5). Campur kosakata, tata bahasa, dan kanji; jika profil menyebut topik yang sering salah, satu soal membahasnya. Jawab HANYA dengan json berbentuk {"questions":[{"question":"...","options":["...","...","...","..."],"answer":0,"explanation":"..."}]}. "answer" adalah indeks opsi yang benar (0–3). Tulis soal dan penjelasan dalam bahasa Indonesia; kata Jepang boleh di soal dan opsi. Penjelasan maksimal 20 kata. Variasikan posisi jawaban benar.`,
	"en": `Create a "daily challenge" for this student: 3 short multiple-choice questions that fit their JLPT target (N5 if unknown). Mix vocabulary, grammar and kanji; if the profile names a topic they often get wrong, one question covers it. Answer ONLY with json shaped like {"questions":[{"question":"...","options":["...","...","...","..."],"answer":0,"explanation":"..."}]}. "answer" is the index of the correct option (0–3). Write questions and explanations in English; Japanese words may appear in questions and options. Explanations at most 20 words. Vary the position of the correct answer.`,
}

// DailyInstruction is the user turn for the daily challenge.
func DailyInstruction(locale string) string {
	if text, ok := dailyInstructions[locale]; ok {
		return text
	}
	return dailyInstructions["id"]
}
