package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"nihongo-master-backend/internal/aichat"
	"nihongo-master-backend/internal/anki"
	"nihongo-master-backend/internal/store"
	"nihongo-master-backend/internal/unlock"
)

// Sensei conversations about the app's own content:
//   - "news:<articleID>" explains phrases selected in an article;
//   - "dictionary:<slug>" explains one dictionary entry;
//   - "anki:<deckID>.<cardIndex>" helps with one built-in flashcard.
const (
	aiNewsType       = "news"
	aiDictionaryType = "dictionary"
	aiAnkiType       = "anki"
)

var aiAnkiIDPattern = regexp.MustCompile(`^([A-Za-z0-9_-]{1,64})\.(\d{1,6})$`)

// maxContentContextRunes bounds article and entry notes sent to the model.
const maxContentContextRunes = 6000

// maxPhraseRunes bounds a selected phrase: one or two sentences.
const maxPhraseRunes = 120

// aiDictionarySlugValid accepts dictionary slugs (often Japanese) without
// path separators or control characters.
func aiDictionarySlugValid(slug string) bool {
	if slug == "" || utf8.RuneCountInString(slug) > 48 || !utf8.ValidString(slug) {
		return false
	}
	for _, r := range slug {
		if r == '/' || r == '\\' || unicode.IsControl(r) || unicode.IsSpace(r) {
			return false
		}
	}
	return true
}

func (s *Server) aiNewsContext(ctx context.Context, articleID string) (aichat.Lesson, error) {
	if s.news == nil {
		return aichat.Lesson{}, store.ErrNotFound
	}
	article, err := s.news.Detail(ctx, articleID, false)
	if err != nil {
		return aichat.Lesson{}, store.ErrNotFound
	}
	var b strings.Builder
	for _, p := range article.Paragraphs {
		if text := strings.TrimSpace(p.Text); text != "" {
			b.WriteString(text)
			b.WriteString("\n")
		}
	}
	return aichat.Lesson{
		Key: aiNewsType + ":" + articleID, Type: aiNewsType, Title: article.Title,
		Content: trimToRunes(article.Title+"\n"+b.String(), maxContentContextRunes),
	}, nil
}

func (s *Server) aiDictionaryContext(ctx context.Context, slug string) (aichat.Lesson, error) {
	if s.dictionary == nil {
		return aichat.Lesson{}, store.ErrNotFound
	}
	raw, err := s.dictionary.CachedWord(ctx, slug)
	if err != nil {
		// Not archived yet: find it through a normal search.
		words, serr := s.dictionary.Search(ctx, slug, 1, "", false)
		if serr != nil {
			return aichat.Lesson{}, store.ErrNotFound
		}
		raw = nil
		for _, entry := range words.Entries {
			var head struct {
				Slug string `json:"slug"`
			}
			if json.Unmarshal(entry, &head) == nil && head.Slug == slug {
				raw = entry
				break
			}
		}
		if raw == nil {
			return aichat.Lesson{}, store.ErrNotFound
		}
	}
	return aichat.Lesson{
		Key: aiDictionaryType + ":" + slug, Type: aiDictionaryType, Title: slug,
		Content: trimToRunes(compactDictionaryEntry(raw), maxContentContextRunes),
	}, nil
}

// compactDictionaryEntry keeps the parts of a jisho-style entry the model
// needs: forms, readings, parts of speech and definitions.
func compactDictionaryEntry(raw json.RawMessage) string {
	var entry struct {
		Japanese []struct {
			Word    string `json:"word"`
			Reading string `json:"reading"`
		} `json:"japanese"`
		Senses []struct {
			Definitions []string `json:"english_definitions"`
			Parts       []string `json:"parts_of_speech"`
		} `json:"senses"`
		JLPT []string `json:"jlpt"`
	}
	if json.Unmarshal(raw, &entry) != nil || len(entry.Japanese) == 0 {
		return string(raw)
	}
	var b strings.Builder
	for _, j := range entry.Japanese {
		fmt.Fprintf(&b, "Form: %s (%s)\n", j.Word, j.Reading)
	}
	if len(entry.JLPT) > 0 {
		fmt.Fprintf(&b, "JLPT: %s\n", strings.Join(entry.JLPT, ", "))
	}
	for i, sense := range entry.Senses {
		fmt.Fprintf(&b, "Sense %d (%s): %s\n", i+1, strings.Join(sense.Parts, ", "), strings.Join(sense.Definitions, "; "))
	}
	return b.String()
}

func (s *Server) aiAnkiContext(lessonID string) (aichat.Lesson, error) {
	match := aiAnkiIDPattern.FindStringSubmatch(lessonID)
	if match == nil {
		return aichat.Lesson{}, store.ErrNotFound
	}
	index, _ := strconv.Atoi(match[2])
	card, err := anki.ReadCard(match[1], index)
	if err != nil {
		return aichat.Lesson{}, store.ErrNotFound
	}
	content := fmt.Sprintf("Front: %s\nBack: %s\n", card.Front, strings.Join(card.Answers, " / "))
	if card.Meaning != "" {
		content += "Meaning: " + card.Meaning + "\n"
	}
	return aichat.Lesson{
		Key: aiAnkiType + ":" + lessonID, Type: aiAnkiType, Title: card.Front,
		Content: trimToRunes(content, maxContentContextRunes),
	}, nil
}

// aiContentAccess applies the access rules of news, dictionary and Anki
// references. It writes the refusal and returns false.
func (s *Server) aiContentAccess(w http.ResponseWriter, r *http.Request, lessonType, lessonID string) bool {
	switch lessonType {
	case aiNewsType:
		if s.news == nil {
			writeError(w, http.StatusNotFound, "not_found", "Berita tidak ditemukan.")
			return false
		}
		return !s.gateNews(w, r, lessonID)
	case aiDictionaryType:
		if s.dictionary == nil {
			writeError(w, http.StatusNotFound, "not_found", "Kamus sedang tidak tersedia.")
			return false
		}
		return true
	case aiAnkiType:
		deckID := aiAnkiIDPattern.FindStringSubmatch(lessonID)[1]
		id := userID(r)
		if _, err := s.store.AnkiDeckFor(id, deckID, s.itemUnlocked(r, id, unlock.KindAnki, deckID)); err != nil {
			writeStoreError(w, err)
			return false
		}
		return true
	}
	return false
}

// aiPhraseInContent reports whether the selected phrase really appears in
// the context, so the free phrase path cannot be used as free chat.
func aiPhraseInContent(phrase, content string) bool {
	squash := func(text string) string {
		return strings.Join(strings.FieldsFunc(text, unicode.IsSpace), "")
	}
	needle := squash(phrase)
	return utf8.RuneCountInString(needle) >= 1 && strings.Contains(squash(content), needle)
}
