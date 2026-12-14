package history

import (
	"context"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

func closeTestReaders(r *Reader) {
	for _, slot := range []*adapterSlot{&r.listReader, &r.followReader} {
		if a := slot.take(); a != nil {
			a.close()
		}
	}
}

func testReader(t *testing.T) *Reader {
	t.Helper()
	root := t.TempDir()
	t.Setenv("ORBIT_TEST_CATALOG_ROOT", root)
	t.Setenv("CODEX_HOME", root)
	r := &Reader{Command: []string{os.Args[0], "-test.run=^TestCatalogAdapter$"}}
	t.Cleanup(func() { closeTestReaders(r) })
	return r
}

func TestCatalogAndFollowReuseIndependentReaders(t *testing.T) {
	r := testReader(t)
	ctx, cancel := context.WithCancel(t.Context())
	first, err := r.Catalog(ctx)
	cancel() // Completed requests must not cancel a returned reader.
	if err != nil {
		t.Fatal(err)
	}
	list := r.listReader.take()
	if list == nil {
		t.Fatal("missing idle catalog reader")
	}
	r.listReader.put(list)
	if b, err := r.Follow(t.Context(), "shared", ""); err != nil || b.Cursor != "next" {
		t.Fatalf("history read: %+v, %v", b, err)
	}
	history := r.followReader.take()
	if history == nil || history == list {
		t.Fatal("listing and following must have separate readers")
	}
	r.followReader.put(history)
	r.invalidateCatalog()
	next, err := r.Catalog(t.Context())
	if err != nil || next == first || next.Sessions["shared"].ID != "shared" {
		t.Fatalf("expected a fresh snapshot: %+v, %v", next, err)
	}
	a := r.listReader.take()
	if a != nil {
		defer a.close()
	}
	if a != list {
		t.Fatal("refresh replaced a healthy adapter")
	}
}

func TestWarmReadRetriesOnlyBrokenProtocol(t *testing.T) {
	r := testReader(t)
	if _, err := r.Catalog(t.Context()); err != nil {
		t.Fatal(err)
	}
	var broken *acp.Client
	calls := 0
	_, err := withReader(t.Context(), r, &r.listReader, func(c *acp.Client) (int, error) {
		calls++
		if calls == 1 {
			broken = c
			return 0, acp.ProtocolError("agent closed stdout before response")
		}
		if c == broken {
			t.Fatal("retried on the broken reader")
		}
		return 0, nil
	})
	if err != nil || calls != 2 {
		t.Fatalf("warm read: calls=%d, err=%v", calls, err)
	}
	calls = 0
	_, err = withReader(t.Context(), r, &r.listReader, func(*acp.Client) (int, error) {
		calls++
		return 0, acp.ErrSessionUnavailable
	})
	if !errors.Is(err, acp.ErrSessionUnavailable) || calls != 1 {
		t.Fatalf("application error: calls=%d, err=%v", calls, err)
	}
	calls = 0
	_, err = withReader(t.Context(), r, &r.listReader, func(*acp.Client) (int, error) {
		calls++
		return 0, acp.ErrFrameTooLarge
	})
	if !errors.Is(err, acp.ErrFrameTooLarge) || calls != 1 || r.listReader.take() != nil {
		t.Fatal("oversized frame was retried or the broken reader was returned to the pool")
	}
}

func TestFollowDoesNotApplyAnUnresumableDelta(t *testing.T) {
	r := testReader(t)
	for _, id := range []string{"missing-cursor", "frozen-cursor"} {
		b, err := r.Follow(t.Context(), id, "old")
		if err != nil || !b.Reset || b.Cursor != "next" || len(b.Changes) != 0 {
			t.Fatalf("%s did not recover from a complete replay: %+v %v", id, b, err)
		}
	}
}

func TestCancelledReadDiscardsAdapter(t *testing.T) {
	r := testReader(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	_, err := withReader(ctx, r, &r.followReader, func(*acp.Client) (int, error) {
		cancel()
		return 1, nil
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("unexpected cancellation result: %v", err)
	}
	if a := r.followReader.take(); a != nil {
		a.close()
		t.Fatal("cancelled adapter was returned for reuse")
	}
}

func TestBusinessErrorsRetainHealthyReader(t *testing.T) {
	r := testReader(t)
	var first *acp.Client
	for _, result := range []error{acp.ErrSessionUnavailable, acp.RPCError(-32602), nil} {
		_, err := withReader(t.Context(), r, &r.followReader, func(c *acp.Client) (int, error) {
			if first == nil {
				first = c
			} else if c != first {
				t.Fatal("business error discarded a healthy adapter")
			}
			return 0, result
		})
		if !errors.Is(err, result) {
			t.Fatal("reader did not preserve the business result")
		}
	}
}

func TestCatalogMissRefreshesOnce(t *testing.T) {
	r := testReader(t)
	r.catalog.Store(&Catalog{Sessions: map[string]Session{}})
	r.expires = time.Now().Add(30 * time.Second)
	if known, err := r.HasSession(t.Context(), "shared"); err != nil || !known {
		t.Fatal("newly published session hidden by a cached miss")
	}
	fresh := r.catalog.Load()
	if known, err := r.HasSession(t.Context(), "missing"); err != nil || known || r.catalog.Load() != fresh {
		t.Fatal("consecutive misses did not share a fresh listing")
	}
}
