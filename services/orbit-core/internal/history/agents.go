// Agents preserves existing Codex IDs and gives Antigravity its own project and
// session IDs. Older mobile clients can select an agent through the project list.
package history

import (
	"context"
	"errors"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

const agyPrefix = "agy-"

type cachedBatch struct {
	batch   Batch
	expires time.Time
}

type batchLoad struct {
	done   chan struct{}
	cancel context.CancelFunc
	batch  Batch
	err    error
	retry  bool
}

type Agents struct {
	primary, agy *Reader
	mu           sync.Mutex
	active       map[string]*agySession
	readCache    map[string]cachedBatch
	loading      map[string]*batchLoad
}

func NewAgents(primary *Reader, executable string) *Agents {
	return &Agents{
		primary:   primary,
		agy:       &Reader{Command: []string{executable, "acp"}, antigravity: true},
		active:    make(map[string]*agySession),
		readCache: make(map[string]cachedBatch),
	}
}
func (a *Agents) SetProjects(store *ProjectStore) { a.primary.Projects = store; a.agy.Projects = store }
func (a *Agents) SetMedia(store media.Store)      { a.primary.Media = store; a.agy.Media = store }

func (a *Agents) CachedLabels(row Session) (string, string) {
	if native, ok := strings.CutPrefix(row.ID, agyPrefix); ok {
		row.ID = native
		row.Project = strings.TrimPrefix(row.Project, agyPrefix)
		return a.agy.CachedLabels(row)
	}
	return a.primary.CachedLabels(row)
}

func (a *Agents) antigravityCatalog(ctx context.Context) (*Catalog, error) {
	bounded, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	return a.agy.Catalog(bounded)
}

// A partial listing is only for display. Never cache it in the reader or
// treat a failed session lookup as a successful empty result.
func (r *Reader) savedCatalog() *Catalog {
	saved, _ := r.Projects.snapshot()
	cat := &Catalog{}
	for _, p := range r.savedProjects(saved) {
		cat.Projects = append(cat.Projects, p)
	}
	return cat
}

func (a *Agents) Catalog(ctx context.Context) (*Catalog, error) {
	// Run independent adapters concurrently. An unavailable provider must not hide
	// the other provider's projects.
	type result struct {
		cat *Catalog
		err error
	}
	ag := make(chan result, 1)
	go func() {
		cat, err := a.antigravityCatalog(ctx)
		ag <- result{cat, err}
	}()
	primary, err := a.primary.Catalog(ctx)
	other := <-ag
	return a.combineCatalogs(primary, err, other.cat, other.err, false)
}

// A project belongs to exactly one provider. The sessions endpoint needs no
// data from the other one, even when both list the same directory.
func (a *Agents) ProjectCatalog(ctx context.Context, projectID string) (*Catalog, error) {
	if !strings.HasPrefix(projectID, agyPrefix) {
		return a.primary.Catalog(ctx)
	}
	cat, err := a.antigravityCatalog(ctx)
	if err != nil {
		return nil, err
	}
	return mergeCatalogs(&Catalog{}, cat), nil
}

func (a *Agents) combineCatalogs(primary *Catalog, primaryErr error, other *Catalog, otherErr error, display bool) (*Catalog, error) {
	if primaryErr != nil && otherErr != nil {
		return nil, errors.Join(primaryErr, otherErr)
	}
	var unavailable []string
	if primaryErr != nil {
		primary = a.primary.fallbackCatalog(display)
		unavailable = append(unavailable, "Codex")
	}
	if otherErr != nil {
		other = a.agy.fallbackCatalog(display)
		unavailable = append(unavailable, "Antigravity")
	}
	out := mergeCatalogs(primary, other)
	out.UnavailableAgents = unavailable
	return out, nil
}

func mergeCatalogs(primary, other *Catalog) *Catalog {
	out := &Catalog{Projects: []Project{}, Sessions: make(map[string]Session, len(primary.Sessions)+len(other.Sessions))}
	out.Projects = append(out.Projects, primary.Projects...)
	for id, s := range primary.Sessions {
		out.Sessions[id] = s
	}
	for _, p := range other.Projects {
		p.ID = agyPrefix + p.ID
		p.Name += " · Antigravity"
		out.Projects = append(out.Projects, p)
	}
	for _, s := range other.Sessions {
		s.ID = agyPrefix + s.ID
		s.Project = agyPrefix + s.Project
		out.Sessions[s.ID] = s
	}
	sort.Slice(out.Projects, func(i, j int) bool {
		l, r := out.Projects[i], out.Projects[j]
		if l.Path == r.Path {
			return l.Name < r.Name
		}
		return l.Path < r.Path
	})
	return out
}
func (a *Agents) NewWriter(ctx context.Context, project string) (string, Writer, error) {
	native, ok := strings.CutPrefix(project, agyPrefix)
	if !ok {
		return a.primary.NewWriter(ctx, project)
	}
	cat, err := a.antigravityCatalog(ctx)
	if err != nil {
		return "", nil, err
	}
	for _, p := range cat.Projects {
		if p.ID == native {
			w, err := a.openSession(ctx, "", p.Path)
			if err != nil {
				return "", nil, err
			}
			a.retain(w)
			a.agy.invalidateCatalog()
			return agyPrefix + w.id, w, nil
		}
	}
	return "", nil, ErrMissingProject
}
func (a *Agents) HasSession(ctx context.Context, id string) (bool, error) {
	if native, ok := strings.CutPrefix(id, agyPrefix); ok {
		return a.agy.HasSession(ctx, native)
	}
	return a.primary.HasSession(ctx, id)
}
func (a *Agents) ArchiveSession(ctx context.Context, id string) error {
	return a.primary.ArchiveSession(ctx, id)
}
func (a *Agents) restore(ctx context.Context, id string) (*agySession, error) {
	cat, err := a.agy.catalogForSession(ctx, id)
	if err != nil {
		return nil, err
	}
	row, ok := cat.Sessions[id]
	if !ok {
		return nil, ErrMissingSession
	}
	for _, p := range cat.Projects {
		if p.ID == row.Project {
			return a.openSession(ctx, id, p.Path)
		}
	}
	return nil, ErrMissingProject
}

const agyReadCacheTTL = 15 * time.Second

func (a *Agents) cacheBatchLocked(id string, batch Batch) {
	if a.readCache == nil {
		a.readCache = make(map[string]cachedBatch)
	}
	now := time.Now()
	if _, replacing := a.readCache[id]; !replacing && len(a.readCache) >= 16 {
		var oldest string
		var expiry time.Time
		for k, v := range a.readCache {
			if !now.Before(v.expires) {
				delete(a.readCache, k)
			} else if expiry.IsZero() || v.expires.Before(expiry) {
				oldest, expiry = k, v.expires
			}
		}
		if len(a.readCache) >= 16 {
			delete(a.readCache, oldest)
		}
	}
	a.readCache[id] = cachedBatch{batch: batch, expires: now.Add(agyReadCacheTTL)}
}

func (a *Agents) retain(w *agySession) {
	a.mu.Lock()
	defer a.mu.Unlock()
	delete(a.readCache, w.id)
	// A read started before takeover must not replace the writer's snapshot,
	// even if this writer closes before session/load finishes.
	if loading := a.loading[w.id]; loading != nil {
		delete(a.loading, w.id)
		loading.cancel()
	}
	w.release = func() {
		snap, snapErr := w.batch("")
		a.mu.Lock()
		defer a.mu.Unlock()
		if a.active[w.id] == w {
			delete(a.active, w.id)
			if snapErr == nil {
				a.cacheBatchLocked(w.id, snap)
			}
		}
	}
	w.client.BindPermissionSession(w.id, w.live.Wake)
	w.client.StartListening(w.observe)
	a.active[w.id] = w
}
func (a *Agents) OpenWriter(ctx context.Context, id string) (Writer, error) {
	native, ok := strings.CutPrefix(id, agyPrefix)
	if !ok {
		return a.primary.OpenWriter(ctx, id)
	}
	w, err := a.restore(ctx, native)
	if err != nil {
		return nil, err
	}
	a.retain(w)
	return w, nil
}
func (a *Agents) Follow(ctx context.Context, id, cursor string) (Batch, error) {
	native, ok := strings.CutPrefix(id, agyPrefix)
	if !ok {
		return a.primary.Follow(ctx, id, cursor)
	}
	for {
		if err := ctx.Err(); err != nil {
			return Batch{}, err
		}
		a.mu.Lock()
		if w := a.active[native]; w != nil {
			a.mu.Unlock()
			return w.batch(cursor)
		}
		if cached, ok := a.readCache[native]; ok && cursor != "" && time.Now().Before(cached.expires) {
			a.mu.Unlock()
			return fromReplay(cached.batch, cursor), nil
		}
		load := a.loading[native]
		if load == nil {
			if a.loading == nil {
				a.loading = make(map[string]*batchLoad)
			}
			readCtx, cancel := context.WithCancel(ctx)
			load = &batchLoad{done: make(chan struct{}), cancel: cancel}
			a.loading[native] = load
			a.mu.Unlock()
			load.batch, load.err = a.replay(readCtx, native)
			cancel()
			a.mu.Lock()
			load.retry = a.loading[native] != load || ctx.Err() != nil
			if a.loading[native] == load {
				delete(a.loading, native)
				if !load.retry && load.err == nil {
					a.cacheBatchLocked(native, load.batch)
				}
			}
			close(load.done)
			a.mu.Unlock()
		} else {
			a.mu.Unlock()
			select {
			case <-ctx.Done():
				return Batch{}, ctx.Err()
			case <-load.done:
			}
		}
		if load.retry {
			// A cancelled leader or a new writer must not fail other readers.
			continue
		}
		if load.err != nil {
			return Batch{}, load.err
		}
		return fromReplay(load.batch, cursor), nil
	}
}

func (a *Agents) replay(ctx context.Context, id string) (Batch, error) {
	w, err := a.restore(ctx, id)
	if err != nil {
		return Batch{}, err
	}
	defer w.Close()
	return w.batch("")
}

func fromReplay(full Batch, cursor string) Batch {
	if cursor == full.Cursor {
		return Batch{Cursor: cursor, Changes: []Change{}}
	}
	return Batch{Reset: true, Truncated: full.Truncated, Cursor: full.Cursor, Changes: append([]Change{}, full.Changes...)}
}
func (a *Agents) Read(ctx context.Context, id string) ([]Message, error) {
	if !strings.HasPrefix(id, agyPrefix) {
		return a.primary.Read(ctx, id)
	}
	b, err := a.Follow(ctx, id, "")
	if err != nil {
		return nil, err
	}
	if b.Truncated {
		return nil, ErrHistoryLimit
	}
	rows := make([]Message, 0, len(b.Changes))
	for _, c := range b.Changes {
		rows = append(rows, c.Message)
	}
	return rows, nil
}

func (a *Agents) AntigravityExecutable() string { return a.agy.Command[0] }
