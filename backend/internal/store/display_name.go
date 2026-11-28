package store

import (
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"
	"unicode"

	"nihongo-master-backend/internal/database"
	"nihongo-master-backend/internal/domain"
	"gorm.io/gorm/clause"
)

// DisplayNameCooldown is how long a user waits between two name changes.
// The first change is always allowed, and an admin reset does not count.
const DisplayNameCooldown = 7 * 24 * time.Hour

const (
	displayNameMinRunes = 2
	displayNameMaxRunes = 30
	// anonymousDisplayName is hidden by leaderboardDisplayName, so an admin
	// reset leaves the user as "Pelajar #1234" until they pick a new name.
	anonymousDisplayName = "Nihongo Learner"
)

// ErrDisplayNameCooldown means the name was changed less than
// DisplayNameCooldown ago. Profile.NameChangeAvailableAt says when it opens.
var ErrDisplayNameCooldown = errors.New("display name changed recently")

var (
	displayNameLink = regexp.MustCompile(`(?i)(https?:|www\.|[a-z0-9-]+\.(com|net|org|id|co|io|me|app|xyz|info|biz|jp|my|sg)\b)`)
	// Phone-number-like: six or more digits, ignoring spaces, dots, dashes,
	// parentheses and a leading plus between them.
	displayNameDigits = regexp.MustCompile(`\d{6,}`)
)

// NormalizeDisplayName trims and collapses whitespace, then rejects names a
// leaderboard should not show: too short or long, control characters,
// e-mail addresses, links and phone numbers. The error wraps ErrInvalid and
// carries an Indonesian message the app shows as-is.
func NormalizeDisplayName(raw string) (string, error) {
	name := strings.Join(strings.Fields(raw), " ")
	length := len([]rune(name))
	switch {
	case length < displayNameMinRunes || length > displayNameMaxRunes:
		return "", fmt.Errorf("%w: Nama harus 2–30 karakter.", ErrInvalid)
	case strings.IndexFunc(name, unicode.IsControl) >= 0:
		return "", fmt.Errorf("%w: Nama berisi karakter yang tidak didukung.", ErrInvalid)
	case strings.Contains(name, "@"):
		return "", fmt.Errorf("%w: Nama tidak boleh berisi alamat email.", ErrInvalid)
	case displayNameLink.MatchString(name):
		return "", fmt.Errorf("%w: Nama tidak boleh berisi link.", ErrInvalid)
	}
	compact := strings.NewReplacer(" ", "", "-", "", ".", "", "(", "", ")", "", "+", "").Replace(name)
	if displayNameDigits.MatchString(compact) {
		return "", fmt.Errorf("%w: Nama tidak boleh berisi nomor telepon.", ErrInvalid)
	}
	return name, nil
}

func (s *MemoryStore) UpdateProfile(userID, displayName, target string) (domain.Profile, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	profile := s.ensureProfileLocked(userID)
	if target = strings.TrimSpace(target); target != "" {
		profile.Target = strings.ToUpper(target)
	}
	email, existing, found := s.accountByIDLocked(userID)
	if strings.TrimSpace(displayName) != "" {
		name, err := NormalizeDisplayName(displayName)
		if err != nil {
			return domain.Profile{}, err
		}
		if name != profile.DisplayName {
			if s.sharedAccountLocked(userID) {
				return domain.Profile{}, fmt.Errorf("%w: Nama akun ini tidak bisa diubah.", ErrInvalid)
			}
			now := s.gamificationNow()
			if found && !existing.NameChangedAt.IsZero() && now.Before(existing.NameChangedAt.Add(DisplayNameCooldown)) {
				return domain.Profile{}, ErrDisplayNameCooldown
			}
			if found {
				// Persist the edited name on the account so a later Google
				// sign-in does not replace it with the Google name.
				existing.CustomDisplayName = name
				existing.NameChangedAt = now.UTC()
				if err := s.saveAccountLocked(email, existing); err != nil {
					return domain.Profile{}, fmt.Errorf("persist display name: %w", err)
				}
			}
			profile.DisplayName = name
		}
	}
	profile.Entitlement = s.entitlementLocked(userID)
	s.profiles[userID] = profile
	result := profile
	if found {
		result.NameChangeAvailableAt = nameChangeAvailableAt(s.accounts[email])
	}
	return result, nil
}

// AdminResetDisplayName replaces a user's chosen name with the anonymous
// default and clears their cooldown so they can choose a new name right away.
func (s *MemoryStore) AdminResetDisplayName(userID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	email, existing, found := s.accountByIDLocked(userID)
	if !found {
		return ErrNotFound
	}
	existing.CustomDisplayName = anonymousDisplayName
	existing.NameChangedAt = time.Time{}
	if err := s.saveAccountLocked(email, existing); err != nil {
		return fmt.Errorf("persist display name: %w", err)
	}
	if profile, ok := s.profiles[userID]; ok {
		profile.DisplayName = anonymousDisplayName
		s.profiles[userID] = profile
	}
	return nil
}

func nameChangeAvailableAt(a account) *time.Time {
	if a.NameChangedAt.IsZero() {
		return nil
	}
	at := a.NameChangedAt.Add(DisplayNameCooldown).UTC()
	return &at
}

func (s *MemoryStore) accountByIDLocked(userID string) (string, account, bool) {
	for email, existing := range s.accounts {
		if existing.ID == userID {
			return email, existing, true
		}
	}
	return "", account{}, false
}

// sharedAccountLocked reports the demo and Play reviewer accounts, which many
// people sign in to, so their name and photo stay fixed.
func (s *MemoryStore) sharedAccountLocked(userID string) bool {
	return userID == database.DemoUserID || (s.playReviewUserID != "" && userID == s.playReviewUserID)
}

func (s *MemoryStore) saveAccountLocked(email string, a account) error {
	if s.billingEnabled {
		raw, err := json.Marshal(a)
		if err != nil {
			return err
		}
		if err = s.ormWriter.Clauses(clause.OnConflict{DoUpdates: clause.AssignmentColumns([]string{"state"})}).Create(&database.Account{ID: a.ID, Email: email, State: raw}).Error; err != nil {
			return err
		}
	}
	s.accounts[email] = a
	return nil
}
