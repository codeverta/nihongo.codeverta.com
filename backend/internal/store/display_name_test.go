package store

import (
	"errors"
	"testing"
	"time"

	"nihongo-master-backend/internal/domain"
)

func TestNormalizeDisplayNameRejectsPersonalData(t *testing.T) {
	for _, tc := range []struct {
		in, want string
		ok       bool
	}{
		{"  Rina   Sakura ", "Rina Sakura", true},
		{"さくら🌸", "さくら🌸", true},
		{"Pelajar 2026", "Pelajar 2026", true},
		{"R", "", false},
		{"Nama yang sangat panjang sekali lebih 30", "", false},
		{"rina@gmail.com", "", false},
		{"cek rina.com", "", false},
		{"https://x.io", "", false},
		{"Rina 0812-3456-789", "", false},
		{"Rina +62 812 3456", "", false},
	} {
		got, err := NormalizeDisplayName(tc.in)
		if tc.ok != (err == nil) || got != tc.want {
			t.Errorf("NormalizeDisplayName(%q) = %q, %v", tc.in, got, err)
		}
		if err != nil && !errors.Is(err, ErrInvalid) {
			t.Errorf("%q: error %v does not wrap ErrInvalid", tc.in, err)
		}
	}
}

func TestDisplayNameCooldownAndAdminReset(t *testing.T) {
	s := NewMemoryStore()
	now := time.Date(2026, 11, 28, 10, 0, 0, 0, time.UTC)
	s.gamificationNow = func() time.Time { return now }
	profile, err := s.AuthenticateGoogle(domain.GoogleIdentity{Subject: "sub-2", Email: "budi@example.com", DisplayName: "Budi Santoso"})
	if err != nil {
		t.Fatal(err)
	}

	// First change is free; the same name again is not a change.
	updated, err := s.UpdateProfile(profile.ID, "Budi N5", "")
	if err != nil {
		t.Fatal(err)
	}
	if updated.Target != profile.Target || updated.NameChangeAvailableAt == nil || !updated.NameChangeAvailableAt.Equal(now.Add(DisplayNameCooldown)) {
		t.Fatalf("unexpected profile after first change: %+v", updated)
	}
	if _, err := s.UpdateProfile(profile.ID, "Budi N5", "JLPT N4"); err != nil {
		t.Fatalf("unchanged name must not hit the cooldown: %v", err)
	}
	if _, err := s.UpdateProfile(profile.ID, "Budi Lagi", ""); !errors.Is(err, ErrDisplayNameCooldown) {
		t.Fatalf("second change within 7 days: got %v", err)
	}

	now = now.Add(DisplayNameCooldown)
	if _, err := s.UpdateProfile(profile.ID, "Budi Lagi", ""); err != nil {
		t.Fatalf("change after cooldown: %v", err)
	}

	if err := s.AdminResetDisplayName(profile.ID); err != nil {
		t.Fatal(err)
	}
	reset := s.Profile(profile.ID)
	if reset.NameChangeAvailableAt != nil || leaderboardDisplayName(reset.DisplayName) != "" {
		t.Fatalf("admin reset must anonymize and clear the cooldown: %+v", reset)
	}
	if _, err := s.UpdateProfile(profile.ID, "Budi Baru", ""); err != nil {
		t.Fatalf("change right after admin reset: %v", err)
	}
}
