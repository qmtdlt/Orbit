package history

import (
	"slices"
	"strings"
	"unicode/utf8"
)

const (
	historyMessages = 50000
	historyBytes    = 16 << 20
	recentMessages  = 512
	recentBytes     = 2 << 20
)

// A cold replay must drain the adapter through the final cursor. Once a
// full snapshot no longer fits, retain a moving tail instead of repeatedly
// failing the same read. Drop in batches so a streaming reply does not
// force a full copy on each chunk. The window changes invalidate deltas.
func (t *transcript) trimHistory() {
	if t.window == 0 {
		if len(t.messages) <= historyMessages && t.size <= historyBytes {
			return
		}
	} else if len(t.messages) <= recentMessages && t.size <= recentBytes {
		return
	}
	t.window++
	start := len(t.messages) - 1
	last := &t.messages[start]
	if len(last.Text) > recentBytes {
		// Even a single message may exceed the limit. Clone its suffix to
		// release the oversized backing store and preserve valid UTF-8.
		i := len(last.Text) - recentBytes/2
		for i < len(last.Text) && !utf8.RuneStart(last.Text[i]) {
			i++
		}
		last.Text = strings.Clone(last.Text[i:])
		delete(t.builders, start)
	}
	size := len(last.Text)
	for start > 0 && len(t.messages)-start < recentMessages/2 {
		n := len(t.messages[start-1].Text)
		if size+n > recentBytes/2 {
			break
		}
		start--
		size += n
	}
	t.messages = slices.Clone(t.messages[start:])
	t.size = size
	t.positions = make(map[string]int, len(t.messages))
	builders := t.builders
	t.builders = nil
	for i, row := range t.messages {
		t.positions[row.ID] = i
		if b := builders[start+i]; b != nil {
			if t.builders == nil {
				t.builders = make(map[int]*strings.Builder)
			}
			t.builders[i] = b
		}
	}
}
