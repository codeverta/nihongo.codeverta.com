package api

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"nihongo-master-backend/internal/store"
)

func TestLearningAssets(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "images", "reading")
	if err := os.MkdirAll(dir, 0755); err != nil {
		t.Fatal(err)
	}
	png := []byte("\x89PNG\r\n\x1a\nimage-content")
	if err := os.WriteFile(filepath.Join(dir, "story-01.png"), png, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "images", "onboarding-japanese-journey.png"), png, 0644); err != nil {
		t.Fatal(err)
	}
	s := NewServer(store.NewMemoryStore(), nil)
	if err := s.ConfigureAssets(root); err != nil {
		t.Fatal(err)
	}
	handler := s.Handler()
	for _, tc := range []struct {
		path   string
		status int
	}{
		{"/assets/images/reading/story-01.png", http.StatusOK},
		{"/assets/images/onboarding-japanese-journey.png", http.StatusOK},
		{"/assets/images/reading/missing.png", http.StatusNotFound},
		{"/assets/images/reading/", http.StatusNotFound},
		{"/assets/", http.StatusNotFound},
		{"/assets/.env", http.StatusNotFound},
		{"/assets/images/reading/content.json", http.StatusNotFound},
		{"/assets/images/reading/..%5c..%5c.env.png", http.StatusNotFound},
	} {
		t.Run(tc.path, func(t *testing.T) {
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, httptest.NewRequest(http.MethodGet, tc.path, nil))
			if w.Code != tc.status {
				t.Fatalf("status = %d, want %d", w.Code, tc.status)
			}
			if tc.status == http.StatusOK {
				if w.Body.String() != string(png) || w.Header().Get("Content-Type") != "image/png" || w.Header().Get("Cache-Control") == "" {
					t.Fatalf("incorrect image response: %v", w.Header())
				}
			}
		})
	}
}

func TestN5VocabularyArtworkIsServedByAssetRoute(t *testing.T) {
	root := filepath.Join("..", "..", "assets")
	server := NewServer(store.NewMemoryStore(), nil)
	if err := server.ConfigureAssets(root); err != nil {
		t.Fatal(err)
	}
	response := httptest.NewRecorder()
	server.Handler().ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/assets/images/vocabulary/n5-theme-01.webp", nil))
	if response.Code != http.StatusOK {
		t.Fatalf("N5 artwork status = %d, want %d", response.Code, http.StatusOK)
	}
	if response.Header().Get("Content-Type") != "image/webp" || response.Body.Len() == 0 || response.Body.Len() > 480*1024 {
		t.Fatalf("N5 artwork must be WebP under the 480 KB mobile-data budget: type=%q bytes=%d", response.Header().Get("Content-Type"), response.Body.Len())
	}
}

func TestCDNAssetsWithoutLocalDirectory(t *testing.T) {
	memory := store.NewMemoryStore()
	s := NewServer(memory, nil)
	// Not on disk and not bundled into the binary.
	request := httptest.NewRequest(http.MethodGet, "/assets/images/reading/not-bundled.webp", nil)
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, request)
	if w.Code != http.StatusNotFound {
		t.Fatalf("missing local/CDN image status = %d", w.Code)
	}
	// A cached miss would hide the image after the deploy that adds it.
	if got := w.Header().Get("Cache-Control"); got != "no-store" {
		t.Fatalf("a missing image must not be cached, Cache-Control = %q", got)
	}
	memory.SetAssetBaseURL("https://cdn.example.com")
	w = httptest.NewRecorder()
	s.Handler().ServeHTTP(w, request)
	if w.Code != http.StatusFound || w.Header().Get("Location") != "https://cdn.example.com/assets/images/reading/not-bundled.webp?v=2" {
		t.Fatalf("CDN redirect = %d %v", w.Code, w.Header())
	}
}

// Production deploys ship only the binary, so the server directory can still
// hold old PNGs while the lessons name WebP files. Those must still load.
func TestBundledImagesFillGapsInAStaleAssetDirectory(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "images", "reading")
	if err := os.MkdirAll(dir, 0755); err != nil {
		t.Fatal(err)
	}
	png := []byte("old-png-image")
	if err := os.WriteFile(filepath.Join(dir, "story-01.png"), png, 0644); err != nil {
		t.Fatal(err)
	}
	for _, withDirectory := range []bool{true, false} {
		s := NewServer(store.NewMemoryStore(), nil)
		if withDirectory {
			if err := s.ConfigureAssets(root); err != nil {
				t.Fatal(err)
			}
		}
		for _, path := range []string{
			"/assets/images/reading/story-01.webp",
			"/assets/images/reading/story-n3-01.webp",
			"/assets/images/vocabulary/n5-theme-01.webp",
			"/assets/images/onboarding-japanese-journey.webp",
		} {
			w := httptest.NewRecorder()
			s.Handler().ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
			if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/webp" || w.Body.Len() == 0 {
				t.Fatalf("directory=%v %s: %d %q", withDirectory, path, w.Code, w.Header().Get("Content-Type"))
			}
		}
	}
}

func TestEveryReadingImageIsBundled(t *testing.T) {
	memory := store.NewMemoryStore()
	handler := NewServer(memory, nil).Handler()
	assets := map[string]bool{}
	for _, level := range []string{"N5", "N4", "N3", "N2", "N1"} {
		for _, summary := range memory.ReadingCourse("", level).Lessons {
			assets[summary.ImageAsset] = true
			lesson, err := memory.ReadingLesson("", summary.ID)
			if err != nil {
				t.Fatal(err)
			}
			for _, page := range lesson.Pages {
				assets[page.ImageAsset] = true
			}
		}
	}
	delete(assets, "")
	if len(assets) == 0 {
		t.Fatal("no reading images found")
	}
	for asset := range assets {
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/"+asset, nil))
		if w.Code != http.StatusOK {
			t.Errorf("%s: %d", asset, w.Code)
		}
	}
}
