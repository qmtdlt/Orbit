package history

import (
	"context"
	"sync"
	"time"
)

const (
	partialAfter = 1500 * time.Millisecond
	displayRetry = 5 * time.Second
)

type catalogSource struct {
	store    *ProjectStore
	revision uint64
}

func (r *Reader) source() catalogSource {
	_, revision := r.Projects.snapshot()
	return catalogSource{r.Projects, revision}
}

// Stale rows are only suitable for the index, which includes unavailableAgents.
// Project access, file lookup and writes must never use the display fallback.
func (r *Reader) fallbackCatalog(display bool) *Catalog {
	if display {
		if last := r.catalog.Load(); last != nil && last.source == r.source() {
			return last
		}
	}
	return r.savedCatalog()
}

type displayRefresh struct {
	mu      sync.Mutex
	current *displayCall
}

type displayCall struct {
	done   chan struct{}
	cancel context.CancelFunc
	source catalogSource
	users  int
	retry  time.Time
	before *Catalog
	result *Catalog
	err    error
}

// One refresh per provider, independent of any one HTTP request. Abandon it
// when the last caller disconnects, but let a slow provider warm the next
// listing after a successful partial response.
func (r *Reader) startDisplay() *displayCall {
	d := &r.display
	d.mu.Lock()
	defer d.mu.Unlock()
	source := r.source()
	if c := d.current; c != nil && c.source == source &&
		(c.retry.IsZero() || (time.Now().Before(c.retry) && c.before == r.catalog.Load())) {
		c.users++
		return c
	}
	timeout := 100 * time.Second
	if r.antigravity {
		timeout = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	c := &displayCall{done: make(chan struct{}), cancel: cancel, source: source, users: 1, before: r.catalog.Load()}
	d.current = c
	go func() {
		defer cancel()
		c.result, c.err = r.Catalog(ctx)
		d.mu.Lock()
		defer d.mu.Unlock()
		if c.err != nil {
			c.retry = time.Now().Add(displayRetry)
		} else if d.current == c {
			d.current = nil
		}
		close(c.done)
	}()
	return c
}

func (r *Reader) releaseDisplay(ctx context.Context, c *displayCall) {
	d := &r.display
	d.mu.Lock()
	defer d.mu.Unlock()
	c.users--
	if c.users == 0 && ctx.Err() != nil {
		c.cancel()
		if d.current == c {
			d.current = nil
		}
	}
}

// DisplayCatalog is for /v1/conversations only. Never return a synthetic
// empty index if neither provider has answered successfully.
func (a *Agents) DisplayCatalog(ctx context.Context) (*Catalog, error) {
	return a.displayCatalog(ctx, partialAfter)
}

func (a *Agents) displayCatalog(ctx context.Context, wait time.Duration) (*Catalog, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	p, g := a.primary.startDisplay(), a.agy.startDisplay()
	defer a.primary.releaseDisplay(ctx, p)
	defer a.agy.releaseDisplay(ctx, g)

	timer := time.NewTimer(wait)
	defer timer.Stop()
	pDone, gDone := p.done, g.done
	var primary, other *Catalog
	pErr, gErr := context.DeadlineExceeded, context.DeadlineExceeded
	slow := false
	for pDone != nil || gDone != nil {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-pDone:
			primary, pErr, pDone = p.result, p.err, nil
		case <-gDone:
			other, gErr, gDone = g.result, g.err, nil
		case <-timer.C:
			slow = true
		}
		if slow && (primary != nil || other != nil) {
			break
		}
	}
	return a.combineCatalogs(primary, pErr, other, gErr, true)
}
