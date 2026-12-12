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
	paths    map[string]string
	revision uint64
}

func LoadProjectStore(file string) (*ProjectStore, error) {
	s := &ProjectStore{file: file, paths: map[string]string{}}
	data, err := os.ReadFile(file)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(data, &s.paths); err != nil || s.paths == nil {
		return nil, errors.New("invalid Orbit project store")
	}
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
	if _, exists := s.paths[p.ID]; exists {
		return p, nil
	}
	next := maps.Clone(s.paths)
	next[p.ID] = path
	data, err := json.Marshal(next)
	if err != nil {
		return Project{}, err
	}
	if err := media.AtomicWrite(s.file, data); err != nil {
		return Project{}, err
	}
	s.paths = next
	s.revision++
	return p, nil
}

// Add replaces the map, so a reader can keep a consistent snapshot while ACP runs.
func (s *ProjectStore) snapshot() (map[string]string, uint64) {
	if s == nil {
		return nil, 0
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.paths, s.revision
}
