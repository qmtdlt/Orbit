package history

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

func (r *Reader) Follow(ctx context.Context, id, cursor string) (Batch, error) {
	return withReader(ctx, r, &r.followReader, func(c *acp.Client) (Batch, error) {
		batch, err := r.readBatch(c, id, cursor)
		// A delta alone may lack the first part of a message. Only trim
		// complete replays, including a retry after an oversized delta.
		incomplete := err == nil && (batch.Cursor == "" || (batch.Cursor == cursor && len(batch.Changes) > 0))
		if cursor != "" && (incomplete || errors.Is(err, acp.ErrInvalidCursor) || errors.Is(err, ErrHistoryLimit)) {
			return r.readBatch(c, id, "")
		}
		return batch, err
	})
}

func (r *Reader) readBatch(c *acp.Client, id, cursor string) (Batch, error) {
	from := map[string]string{"type": "start"}
	if cursor != "" {
		from = map[string]string{"type": "cursor", "cursorId": cursor}
	}
	t := transcript{media: r.Media, positions: map[string]int{}, messages: []Change{}, recent: cursor == ""}
	var result struct{ CursorID string }
	err := c.Call("_session/read", map[string]any{"sessionId": id, "replayFrom": from}, &result,
		func(m string, p json.RawMessage) { t.observe(id, m, p) })
	if err != nil {
		return Batch{}, err
	}
	if t.err != nil {
		return Batch{}, t.err
	}
	if t.window != 0 && result.CursorID == "" {
		return Batch{}, ErrHistoryLimit
	}
	return Batch{Reset: cursor == "", Truncated: t.window != 0, Cursor: result.CursorID, Changes: t.messages}, nil
}
