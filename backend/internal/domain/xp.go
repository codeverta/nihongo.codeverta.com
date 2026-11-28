package domain

// XPGain is what one finished activity earned, returned with its result so
// the app can show "+N XP" and the current streak. CompletionID names the
// activity for a later "double XP" claim.
type XPGain struct {
	Awarded      int    `json:"awarded"`
	Total        int    `json:"total"`
	Streak       int    `json:"streak"`
	CompletionID string `json:"completionId"`
	// Kind is the completion's group for the double XP switches: lessons,
	// exams or practice. Empty for activities that cannot be doubled.
	Kind string `json:"kind,omitempty"`
	// StreakMilestone is the streak milestone this activity reached (7 for a
	// 7-day streak), 0 if none; StreakBonusXP is its bonus, already in Total.
	StreakMilestone int `json:"streakMilestone,omitempty"`
	// StreakExtended is true for the activity that made today count for the
	// streak (the app celebrates it once).
	StreakExtended bool `json:"streakExtended,omitempty"`
	StreakBonusXP   int `json:"streakBonusXp,omitempty"`
}
