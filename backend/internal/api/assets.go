package api

import (
	"fmt"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"

	bundled "nihongo-master-backend/assets"
)

// ConfigureAssets serves learning images independently of the mobile bundle.
func (s *Server) ConfigureAssets(directory string) error {
	absolute, err := filepath.Abs(directory)
	if err != nil {
		return err
	}
	info, err := os.Stat(absolute)
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return fmt.Errorf("asset path is not a directory: %s", absolute)
	}
	s.assetDirectory = absolute
	return nil
}

// assetFS serves an image from the server's asset directory when it has it,
// otherwise from the copy bundled into the binary. Deploys ship only the
// binary, so the directory may miss images newer than the running code.
type assetFS struct {
	disk http.FileSystem
}

func (a assetFS) Open(name string) (http.File, error) {
	if a.disk != nil {
		if file, err := a.disk.Open(name); err == nil {
			return file, nil
		}
	}
	return http.FS(bundled.Images).Open(name)
}

// has reports whether either source holds key (relative, slash-separated).
func (a assetFS) has(directory, key string) bool {
	if diskHas(directory, key) {
		return true
	}
	info, err := fs.Stat(bundled.Images, key)
	return err == nil && !info.IsDir()
}

func diskHas(directory, key string) bool {
	if directory == "" {
		return false
	}
	info, err := os.Stat(filepath.Join(directory, filepath.FromSlash(key)))
	return err == nil && !info.IsDir()
}

func (s *Server) registerAssets(mux *http.ServeMux) {
	source := assetFS{}
	if s.assetDirectory != "" {
		source.disk = http.Dir(s.assetDirectory)
	}
	files := http.StripPrefix("/assets/", http.FileServer(source))
	mux.Handle("GET /assets/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		key := strings.TrimPrefix(r.URL.Path, "/assets/")
		parts := strings.Split(key, "/")
		// Only public learning images; never expose directory listings or config files.
		isOnboarding := key == "images/onboarding-japanese-journey.webp" || key == "images/onboarding-japanese-journey.png"
		isHomeBanner := false
		for _, imageURL := range defaultBannerImages {
			legacyPNG := strings.TrimSuffix(imageURL, ".webp") + ".png"
			if "/assets/"+key == imageURL || "/assets/"+key == legacyPNG {
				isHomeBanner = true
				break
			}
		}
		isLearning := len(parts) == 3 && parts[0] == "images" &&
			(parts[1] == "reading" || parts[1] == "vocabulary") &&
			path.Clean(key) == key && !strings.Contains(key, "\\") &&
			(strings.HasSuffix(parts[2], ".webp") || strings.HasSuffix(parts[2], ".png"))
		if !isOnboarding && !isLearning && !isHomeBanner {
			http.NotFound(w, r)
			return
		}
		webpKey := key
		if strings.HasSuffix(key, ".png") {
			webpKey = strings.TrimSuffix(key, ".png") + ".webp"
		}
		hasKey, hasWebP := source.has(s.assetDirectory, key), source.has(s.assetDirectory, webpKey)
		if !hasKey && !hasWebP {
			// Neither the server directory nor the bundle has it: try the CDN.
			remote := s.store.AssetURL("assets/" + webpKey)
			parsed, err := url.Parse(remote)
			if err == nil && parsed.Host != "" && (parsed.Scheme == "https" || parsed.Scheme == "http") {
				w.Header().Set("Cache-Control", "public, max-age=86400")
				http.Redirect(w, r, remote, http.StatusFound)
				return
			}
			// Never let a CDN keep a miss: the image may ship with the next deploy.
			w.Header().Set("Cache-Control", "no-store")
			http.NotFound(w, r)
			return
		}
		// Only a response that carries the image may be cached.
		w.Header().Set("Cache-Control", "public, max-age=86400")
		w.Header().Del("Content-Type")
		// An old app asking for a PNG gets the WebP when one exists, unless
		// only the PNG is on the server directory and the WebP is not.
		if webpKey != key && hasWebP && (!hasKey || diskHas(s.assetDirectory, webpKey)) {
			r = r.Clone(r.Context())
			r.URL.Path = "/assets/" + webpKey
		}
		files.ServeHTTP(w, r)
	}))
}
