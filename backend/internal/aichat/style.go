package aichat

import (
	"fmt"
	"strings"
)

// Style is the personality Sensei answers with. The rules in the system
// prompt always come first; a style only changes the tone.
type Style string

const (
	StyleFormal   Style = "formal" // the default, the original Sensei
	StyleCasual   Style = "casual"
	StyleRoast    Style = "roast"
	StyleCheer    Style = "cheer"
	StyleSenseiJP Style = "sensei_jp"
)

// Styles lists every style in display order.
var Styles = []Style{StyleFormal, StyleCasual, StyleCheer, StyleRoast, StyleSenseiJP}

// ParseStyle validates a client-supplied style. Empty means the default.
func ParseStyle(value string) (Style, bool) {
	if value == "" {
		return StyleFormal, true
	}
	for _, s := range Styles {
		if Style(value) == s {
			return s, true
		}
	}
	return "", false
}

// Locked reports whether a free account needs Lifetime Access or a rewarded
// ad (valid for the rest of the WIB day) to use the style.
func (s Style) Locked() bool { return s == StyleRoast || s == StyleSenseiJP }

var styleInstructions = map[Style]string{
	StyleFormal: "",
	StyleCasual: "TONE: relaxed and friendly, like a helpful older classmate. Address the student informally (\"kamu\" in Indonesian). At most one emoji per answer.",
	StyleCheer:  "TONE: warm and encouraging. Acknowledge the student's effort first, treat mistakes as a normal step of learning, and end with one short motivating line (still within the word limit).",
	StyleRoast: "TONE: playful roast. Tease the student's mistake with witty, light sarcasm, then still teach it clearly and correctly. " +
		"Mock only the mistake, never the person: no insults about intelligence, appearance, religion, ethnicity, gender, age or disability, and no profanity. " +
		"If there is no mistake, give grudging, funny praise.",
	StyleSenseiJP: "TONE: a strict but caring traditional Japanese teacher. Short, firm sentences. Sprinkle short Japanese phrases such as 頑張って, だめ, よくできました, giving the meaning the first time each appears.",
}

// LearnerProfile is the small, server-built summary of a student that makes
// personal answers feel personal. It is never part of a shared cached answer.
type LearnerProfile struct {
	Target     string // e.g. "N4"
	Level      int
	StreakDays int
	// WeakAreas are short topic names the student often gets wrong.
	WeakAreas []string
}

func (p LearnerProfile) render() string {
	var parts []string
	if p.Target != "" {
		parts = append(parts, "target "+p.Target)
	}
	if p.Level > 0 {
		parts = append(parts, fmt.Sprintf("app level %d", p.Level))
	}
	if p.StreakDays > 0 {
		parts = append(parts, fmt.Sprintf("%d-day study streak", p.StreakDays))
	}
	if len(p.WeakAreas) > 0 {
		parts = append(parts, "often struggles with "+strings.Join(p.WeakAreas, ", "))
	}
	if len(parts) == 0 {
		return ""
	}
	return "STUDENT PROFILE (from the app, use it only when it helps the answer): " + strings.Join(parts, "; ") + "."
}

// PromptOptions are the per-request settings for BuildMessages.
type PromptOptions struct {
	Locale string
	Style  Style
	// Profile is ignored for cacheable answers, which every student shares.
	Profile *LearnerProfile
	// InteractiveQuiz asks the quiz chip for JSON instead of Markdown.
	InteractiveQuiz bool
}
