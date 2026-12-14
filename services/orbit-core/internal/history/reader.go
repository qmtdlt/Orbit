package history

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

// Listing and following have separate slots. Each holds at most one idle
// Codex process, and each checked-out stdio connection has exactly one caller.
type adapterSlot struct {
	mu   sync.Mutex
	idle *readAdapter
}

type readAdapter struct {
	client *acp.Client
	cancel context.CancelFunc
	expiry *time.Timer
}

func (a *readAdapter) close() {
	if a.client != nil {
		a.client.Close()
	}
	a.cancel()
}

func (s *adapterSlot) take() *readAdapter {
	s.mu.Lock()
	defer s.mu.Unlock()
	a := s.idle
	s.idle = nil
	if a != nil && a.expiry.Stop() {
		return a
	}
	// If Stop lost the race, the timer owns the process and will close it.
	return nil
}

func (s *adapterSlot) put(a *readAdapter) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.idle != nil {
		go a.close()
		return
	}
	s.idle = a
	a.expiry = time.AfterFunc(5*time.Minute, func() {
		s.mu.Lock()
		if s.idle == a {
			s.idle = nil
		}
		s.mu.Unlock()
		a.close()
	})
}

func withReader[T any](ctx context.Context, r *Reader, slot *adapterSlot, query func(*acp.Client) (T, error)) (T, error) {
	var zero T
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	if r.antigravity {
		c, err := r.open(ctx)
		if err != nil {
			return zero, err
		}
		defer c.Close()
		return query(c)
	}
	if a := slot.take(); a != nil {
		result, err := readOnce(ctx, r, slot, a, query)
		// An idle adapter may have exited. Retry only a broken protocol on
		// a reused connection, never an application error or a cancelled read.
		var protocol acp.ProtocolError
		if !errors.As(err, &protocol) || errors.Is(err, acp.ErrFrameTooLarge) || ctx.Err() != nil {
			return result, err
		}
	}
	return readOnce(ctx, r, slot, nil, query)
}

func readOnce[T any](ctx context.Context, r *Reader, slot *adapterSlot, a *readAdapter, query func(*acp.Client) (T, error)) (T, error) {
	var lifetime context.Context
	if a == nil {
		a = &readAdapter{}
		lifetime, a.cancel = context.WithCancel(context.Background())
	}
	stop := context.AfterFunc(ctx, a.cancel)
	reusable := false
	defer func() {
		// Detach before publishing the reader. A late cancellation from the
		// previous request must never interrupt the next one.
		if stop() && reusable {
			slot.put(a)
		} else {
			go a.close()
		}
	}()
	var zero T
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	if a.client == nil {
		client, err := r.open(lifetime)
		if err != nil {
			return zero, err
		}
		a.client = client
	}
	result, err := query(a.client)
	if ctx.Err() != nil {
		return zero, ctx.Err()
	}
	var protocol acp.ProtocolError
	select {
	case <-a.client.Done():
		// A final valid response can race process exit.
	default:
		reusable = !errors.As(err, &protocol)
	}
	return result, err
}
