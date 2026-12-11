package history

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

// Keep one initialized reader warm between polls. While checked out, its
// stdio connection belongs exclusively to one request.
type readAdapter struct {
	lifetime context.Context
	client   *acp.Client
	cancel   context.CancelFunc
	expiry   *time.Timer
}

func (a *readAdapter) close() {
	if a.client != nil {
		a.client.Close()
	}
	a.cancel()
}

func (r *Reader) takeIdle() *readAdapter {
	r.idleMu.Lock()
	defer r.idleMu.Unlock()
	a := r.idle
	r.idle = nil
	if a != nil && a.expiry.Stop() {
		return a
	}
	return nil
}

func (r *Reader) keepIdle(a *readAdapter) {
	r.idleMu.Lock()
	if r.idle != nil {
		r.idleMu.Unlock()
		a.close()
		return
	}
	r.idle = a
	a.expiry = time.AfterFunc(30*time.Second, func() {
		r.idleMu.Lock()
		if r.idle == a {
			r.idle = nil
		}
		r.idleMu.Unlock()
		a.close()
	})
	r.idleMu.Unlock()
}

func (r *Reader) Follow(ctx context.Context, id, cursor string) (batch Batch, err error) {
	a := r.takeIdle()
	if a == nil {
		lifetime, cancel := context.WithCancel(context.Background())
		a = &readAdapter{lifetime: lifetime, cancel: cancel}
	}
	stop := context.AfterFunc(ctx, a.cancel)
	defer func() {
		if stop() && err == nil {
			r.keepIdle(a)
		} else {
			a.close()
		}
	}()
	if a.client == nil {
		a.client, err = r.open(a.lifetime)
		if err != nil {
			return Batch{}, err
		}
	}
	batch, err = r.readBatch(a.client, id, cursor)
	if cursor != "" && errors.Is(err, acp.ErrInvalidCursor) {
		return r.readBatch(a.client, id, "")
	}
	return batch, err
}

func (r *Reader) readBatch(c *acp.Client, id, cursor string) (Batch, error) {
	from := map[string]string{"type": "start"}
	if cursor != "" {
		from = map[string]string{"type": "cursor", "cursorId": cursor}
	}
	t := transcript{media: r.Media, positions: map[string]int{}, messages: []Change{}}
	var result struct{ CursorID string }
	err := c.Call("_session/read", map[string]any{"sessionId": id, "replayFrom": from}, &result,
		func(m string, p json.RawMessage) { t.observe(id, m, p) })
	if err != nil {
		return Batch{}, err
	}
	if t.err != nil {
		return Batch{}, t.err
	}
	return Batch{Reset: cursor == "", Cursor: result.CursorID, Changes: t.messages}, nil
}
