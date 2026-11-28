package aichat

import (
	"context"
	"errors"
	"time"
)

// retryDelay is the pause before the single retry.
var retryDelay = 600 * time.Millisecond

// StreamWithRetry calls c.Stream and retries once when the attempt failed
// before any text reached the student and the failure looks temporary
// (network error, HTTP 429 or 5xx, a stream cut off before its first token).
// Once a fragment was sent, retrying would duplicate text, so it never does.
func StreamWithRetry(ctx context.Context, c Completer, req CompletionRequest, onDelta func(string) error) (Completion, bool, error) {
	sent := false
	wrapped := func(delta string) error {
		sent = true
		return onDelta(delta)
	}
	completion, err := c.Stream(ctx, req, wrapped)
	if err == nil || sent || !retryable(err) || ctx.Err() != nil {
		return completion, false, err
	}
	select {
	case <-ctx.Done():
		return completion, false, err
	case <-time.After(retryDelay):
	}
	completion, err = c.Stream(ctx, req, wrapped)
	return completion, true, err
}

func retryable(err error) bool {
	var upstream *UpstreamError
	if errors.As(err, &upstream) {
		return upstream.Status == 429 || upstream.Status >= 500
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return false
	}
	// Network errors, decoding errors and early stream ends are transient.
	return true
}
