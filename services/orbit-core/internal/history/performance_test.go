package history

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestBatchCursorAndImmutableChunkPrefixes(t *testing.T) {
	w := agySession{id: "s", transcript: transcript{positions: map[string]int{}}}
	event := func(update string) {
		w.observe("session/update", []byte(`{"sessionId":"s","update":`+update+`}`))
	}
	read := func(cursor string) Batch {
		t.Helper()
		b, err := w.batch(cursor)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	event(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"甲"}}`)
	event(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"乙"}}`)
	first := read("")
	if b := read(first.Cursor); b.Reset || b.Cursor != first.Cursor || len(b.Changes) != 0 {
		t.Fatalf("unchanged: %+v", b)
	}
	event(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"丙"}}`)
	second := read(first.Cursor)
	if second.Reset || len(second.Changes) != 1 || !second.Changes[0].Append || second.Changes[0].Text != "丙" {
		t.Fatalf("increment: %+v", second)
	}
	event(`{"sessionUpdate":"agent_message","content":[{"type":"text","text":"替换"}]}`)
	event(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"。"}}`)
	replaced := read(second.Cursor)
	if !replaced.Reset || len(replaced.Changes) != 1 || replaced.Changes[0].Text != "替换。" ||
		first.Changes[0].Text != "甲乙" || second.Changes[0].Text != "丙" {
		t.Fatalf("replacement or old snapshot mutated: %+v %+v %+v", first, second, replaced)
	}
	event(`{"sessionUpdate":"user_message_chunk","content":{"type":"resource_link","name":"a.txt","uri":"file:///a.txt"}}`)
	attached := read(replaced.Cursor)
	if attached.Reset || len(attached.Changes) != 1 || !slices.Equal(attached.Changes[0].Files, []string{"a.txt"}) {
		t.Fatalf("file-only change: %+v", attached)
	}
}

func TestSharedReplayHonorsEachCursorAndCancellation(t *testing.T) {
	a := NewAgents(&Reader{}, "")
	load := &batchLoad{done: make(chan struct{}), batch: Batch{Reset: true, Cursor: "new", Changes: []Change{{ID: "1"}}}}
	a.loading = map[string]*batchLoad{"s": load}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := a.Follow(ctx, "agy-s", "old"); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled follower: %v", err)
	}
	close(load.done)
	full, err := a.Follow(t.Context(), "agy-s", "")
	if err != nil || !full.Reset || len(full.Changes) != 1 {
		t.Fatalf("initial replay: %+v %v", full, err)
	}
	full.Changes[0].ID = "changed"
	other, err := a.Follow(t.Context(), "agy-s", "old")
	if err != nil || !other.Reset || other.Changes[0].ID != "1" {
		t.Fatalf("shared rows changed: %+v %v", other, err)
	}
	empty, err := a.Follow(t.Context(), "agy-s", "new")
	if err != nil || empty.Reset || empty.Changes == nil || len(empty.Changes) != 0 {
		t.Fatalf("unchanged replay: %+v %v", empty, err)
	}
}

func TestDisplayCatalogSlowProviderKeepsItsOwnSnapshot(t *testing.T) {
	a := NewAgents(&Reader{}, "")
	a.primary.catalog.Store(&Catalog{Sessions: map[string]Session{"live": {ID: "live"}}})
	a.primary.expires = time.Now().Add(time.Minute)
	a.agy.Command = nil
	a.agy.catalog.Store(&Catalog{Sessions: map[string]Session{"old": {ID: "old"}}})
	gate := a.agy.catalogGate()
	gate <- struct{}{}
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	cat, err := a.displayCatalog(ctx, 0)
	<-gate
	if err != nil || !slices.Equal(cat.UnavailableAgents, []string{"Antigravity"}) ||
		cat.Sessions["live"].ID != "live" || cat.Sessions["agy-old"].ID != "agy-old" {
		t.Fatalf("unexpected partial index: %+v %v", cat, err)
	}
	cat, err = a.Catalog(ctx)
	if err != nil || len(cat.Sessions) != 1 || cat.Sessions["live"].ID != "live" {
		t.Fatalf("normal catalog used a stale display fallback: %+v %v", cat, err)
	}
	reconfigured := &Reader{Projects: &ProjectStore{}}
	reconfigured.catalog.Store(a.agy.catalog.Load())
	if len(reconfigured.fallbackCatalog(true).Sessions) != 0 {
		t.Fatal("reused a snapshot from a different project store")
	}
}

func TestDisplayRefreshSharedAndCancelled(t *testing.T) {
	r := &Reader{}
	gate := r.catalogGate()
	gate <- struct{}{}
	defer func() { <-gate }()
	first, second := r.startDisplay(), r.startDisplay()
	if first != second {
		t.Fatal("concurrent calls started independent refreshes")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	r.releaseDisplay(ctx, first)
	select {
	case <-second.done:
		t.Fatal("the cancelled caller interrupted the other reader")
	default:
	}
	r.releaseDisplay(ctx, second)
	select {
	case <-second.done:
		if !errors.Is(second.err, context.Canceled) {
			t.Fatalf("unexpected result: %v", second.err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("orphaned display refresh")
	}
}

func TestDisplayBackoffEndsOnRevisionChange(t *testing.T) {
	r := &Reader{Projects: &ProjectStore{}}
	start := func() *displayCall {
		c := r.startDisplay()
		<-c.done
		r.releaseDisplay(t.Context(), c)
		return c
	}
	first := start()
	if first.err == nil || start() != first {
		t.Fatal("failing provider did not back off")
	}
	r.Projects.revision++
	if start() == first {
		t.Fatal("reused an error for a changed project set")
	}
}

func TestProjectCatalogDoesNotWaitForOtherProvider(t *testing.T) {
	a := NewAgents(&Reader{}, "")
	gate := a.primary.catalogGate()
	gate <- struct{}{}
	defer func() { <-gate }()
	a.agy.catalog.Store(&Catalog{
		Projects: []Project{{ID: "p", Name: "project"}},
		Sessions: map[string]Session{"s": {ID: "s", Project: "p"}},
	})
	a.agy.expires = time.Now().Add(time.Minute)
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	cat, err := a.ProjectCatalog(ctx, "agy-p")
	if err != nil || len(cat.Projects) != 1 || cat.Projects[0].ID != "agy-p" || cat.Sessions["agy-s"].Project != "agy-p" {
		t.Fatalf("project-scoped listing: %+v %v", cat, err)
	}
}

func BenchmarkUnchangedAntigravityBatch(b *testing.B) {
	for _, mib := range []int{1, 8, 15} {
		b.Run(fmt.Sprintf("%dMiB", mib), func(b *testing.B) {
			w := new(agySession)
			w.transcript.messages = []Change{{Message: Message{Role: "assistant", Text: strings.Repeat("x", mib<<20)}, ID: "m"}}
			first, err := w.batch("")
			if err != nil {
				b.Fatal(err)
			}
			b.ReportAllocs()
			for b.Loop() {
				if batch, err := w.batch(first.Cursor); err != nil || len(batch.Changes) != 0 {
					b.Fatal("unexpected changes", err)
				}
			}
		})
	}
}

func BenchmarkTranscriptChunks(b *testing.B) {
	frame := []byte(`{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","messageId":"m","content":{"type":"text","text":"` +
		strings.Repeat("x", 1024) + `"}}}`)
	for _, chunks := range []int{512, 1024, 2048} {
		b.Run(fmt.Sprintf("%dKiB", chunks), func(b *testing.B) {
			b.ReportAllocs()
			b.SetBytes(int64(chunks * 1024))
			for b.Loop() {
				tr := transcript{positions: map[string]int{}}
				for range chunks {
					tr.observe("s", "session/update", frame)
				}
				if tr.err != nil || len(tr.messages) != 1 || len(tr.messages[0].Text) != chunks*1024 {
					b.Fatal("unexpected transcript", tr.err)
				}
			}
		})
	}
}
