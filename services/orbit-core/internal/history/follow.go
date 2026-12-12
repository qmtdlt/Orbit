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
		if cursor != "" && errors.Is(err, acp.ErrInvalidCursor) {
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
