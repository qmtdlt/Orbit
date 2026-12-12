package history

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"sync"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

// ProjectStore holds folders explicitly selected on this host, including ones
// that have no ACP sessions yet. Each provider keeps its native project IDs.
type ProjectStore struct {
	mu       sync.Mutex
	file     string
	state    projectState
	revision uint64
}

type projectState struct {
	Paths   map[string]string `json:"paths"`
	Removed map[string]bool   `json:"removed,omitempty"`
}

func LoadProjectStore(file string) (*ProjectStore, error) {
	s := &ProjectStore{file: file, state: projectState{Paths: map[string]string{}}}
	data, err := os.ReadFile(file)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	var state projectState
	if err := json.Unmarshal(data, &state); err != nil {
		return nil, err
	}
	if state.Paths == nil {
		// Earlier versions stored only the ID-to-path map.
		if err := json.Unmarshal(data, &state.Paths); err != nil || state.Paths == nil {
			return nil, errors.New("invalid Orbit project store")
		}
	}
	s.state = state
	return s, nil
}

func folderProject(path string) Project {
	hash := sha256.Sum256([]byte(projectPathKey(path)))
	return Project{ID: fmt.Sprintf("%x", hash[:12]), Name: filepath.Base(path), Path: path}
}

func (s *ProjectStore) Add(path string, antigravity bool) (Project, error) {
	p := folderProject(path)
	if antigravity {
		p.ID = agyPrefix + p.ID
		p.Name += " · Antigravity"
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, exists := s.state.Paths[p.ID]; exists && !s.state.Removed[p.ID] {
		return p, nil
	}
	next := projectState{Paths: maps.Clone(s.state.Paths), Removed: maps.Clone(s.state.Removed)}
	next.Paths[p.ID] = path
	delete(next.Removed, p.ID)
	return p, s.save(next)
}

func (s *ProjectStore) Remove(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state.Removed[id] {
		return nil
	}
	next := s.state
	next.Removed = make(map[string]bool, len(s.state.Removed)+1)
	maps.Copy(next.Removed, s.state.Removed)
	next.Removed[id] = true
	return s.save(next)
}

// Keep the full catalog for session access, even when a project is unlisted.
func (s *ProjectStore) SplitByVisibility(projects []Project) (listed, removed []Project) {
	s.mu.Lock()
	defer s.mu.Unlock()
	listed = make([]Project, 0, len(projects))
	removed = []Project{}
	for _, p := range projects {
		if s.state.Removed[p.ID] {
			removed = append(removed, p)
		} else {
			listed = append(listed, p)
		}
	}
	return listed, removed
}

func (s *ProjectStore) save(next projectState) error {
	data, err := json.Marshal(next)
	if err != nil {
		return err
	}
	if err := media.AtomicWrite(s.file, data); err != nil {
		return err
	}
	s.state = next
	s.revision++
	return nil
}

// Add replaces the map, so a reader can keep a consistent snapshot while ACP runs.
func (s *ProjectStore) snapshot() (map[string]string, uint64) {
	if s == nil {
		return nil, 0
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state.Paths, s.revision
}
