// Package assets bundles the public learning images into the API binary.
//
// Production deploys ship only the binary, so an image directory on the
// server can lag behind the lesson data (for example it still held the old
// PNGs after the lessons moved to WebP). Serving from this bundle keeps every
// image a lesson names available on the API origin.
package assets

import "embed"

// Images holds images/** as committed with this build.
//
//go:embed images
var Images embed.FS
