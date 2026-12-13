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

type Agents struct {
	primary, agy *Reader
	mu           sync.Mutex
	active       map[string]*agySession
	readCache    map[string]cachedBatch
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
	if other.err != nil && err != nil {
		return nil, errors.Join(err, other.err)
	}
	out := &Catalog{Projects: []Project{}, Sessions: map[string]Session{}}
	if err != nil {
		primary = a.primary.savedCatalog()
		out.UnavailableAgents = append(out.UnavailableAgents, "Codex")
	}
	if other.err != nil {
		other.cat = a.agy.savedCatalog()
		out.UnavailableAgents = append(out.UnavailableAgents, "Antigravity")
	}
	out.Projects = append(out.Projects, primary.Projects...)
	for id, s := range primary.Sessions {
		out.Sessions[id] = s
	}
	for _, p := range other.cat.Projects {
		p.ID = agyPrefix + p.ID
		p.Name += " · Antigravity"
		out.Projects = append(out.Projects, p)
	}
	for _, s := range other.cat.Sessions {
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
	return out, nil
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
	if len(a.readCache) >= 16 {
		for k, v := range a.readCache {
			if !now.Before(v.expires) {
				delete(a.readCache, k)
			}
		}
		if len(a.readCache) >= 16 {
			clear(a.readCache)
		}
	}
	a.readCache[id] = cachedBatch{batch: batch, expires: now.Add(agyReadCacheTTL)}
}

func (a *Agents) retain(w *agySession) {
	a.mu.Lock()
	defer a.mu.Unlock()
	delete(a.readCache, w.id)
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
	a.mu.Lock()
	w := a.active[native]
	if w == nil && cursor != "" {
		if cached, ok := a.readCache[native]; ok && time.Now().Before(cached.expires) {
			a.mu.Unlock()
			if cursor == cached.batch.Cursor {
				return Batch{Cursor: cursor, Changes: []Change{}}, nil
			}
			return Batch{Reset: true, Cursor: cached.batch.Cursor, Changes: append([]Change(nil), cached.batch.Changes...)}, nil
		}
	}
	a.mu.Unlock()
	if w == nil {
		var err error
		w, err = a.restore(ctx, native)
		if err != nil {
			return Batch{}, err
		}
		defer w.Close()
		full, err := w.batch("")
		if err != nil {
			return Batch{}, err
		}
		a.mu.Lock()
		if a.active[native] == nil {
			a.cacheBatchLocked(native, full)
		}
		a.mu.Unlock()
		if cursor == full.Cursor {
			return Batch{Cursor: cursor, Changes: []Change{}}, nil
		}
		return full, nil
	}
	return w.batch(cursor)
}
func (a *Agents) Read(ctx context.Context, id string) ([]Message, error) {
	if !strings.HasPrefix(id, agyPrefix) {
		return a.primary.Read(ctx, id)
	}
	b, err := a.Follow(ctx, id, "")
	if err != nil {
		return nil, err
	}
	rows := make([]Message, 0, len(b.Changes))
	for _, c := range b.Changes {
		rows = append(rows, c.Message)
	}
	return rows, nil
}

func (a *Agents) AntigravityExecutable() string { return a.agy.Command[0] }
