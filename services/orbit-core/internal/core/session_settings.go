package core

import (
	"encoding/json"
	"errors"
	"log"
	"os"
	"path/filepath"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/acp"
)

// Only generation options belong to the conversation. In particular, never
// replay another device's approval level or collaboration mode on takeover.
type sessionSettings struct {
	Model    string `json:"model,omitempty"`
	Effort   string `json:"reasoning_effort,omitempty"`
	FastMode string `json:"fast-mode,omitempty"`
}

func (settings sessionSettings) apply(client liveWriter) error {
	for _, pref := range []struct{ id, value string }{
		{"model", settings.Model}, {"reasoning_effort", settings.Effort}, {"fast-mode", settings.FastMode},
	} {
		if pref.value == "" {
			continue
		}
		// A model change may replace the available effort levels and speeds.
		// Do not send obsolete or other-agent options to the adapter.
		snapshot, _ := client.Snapshot()
		if current, supported := optionValue(snapshot, pref.id, pref.value); supported && current != pref.value {
			if _, err := configureChecked(client, pref.id, pref.value); err != nil {
				return err
			}
		}
	}
	return nil
}

func (s *Server) settingsPath(id string) string {
	return filepath.Join(filepath.Dir(s.outboxDir), "session-settings", digest(id)+".json")
}

// Holding the writer reservation is enough here. No other writer can commit
// to this session until takeover finishes. Keep the adapter usable if the
// local record is damaged or a previously supported selection was retired.
func (s *Server) resumeSessionSettings(id string, client liveWriter) (sessionSettings, error) {
	if s.outboxDir == "" {
		return sessionSettings{}, nil
	}
	var saved sessionSettings
	data, err := os.ReadFile(s.settingsPath(id))
	if errors.Is(err, os.ErrNotExist) {
		return saved, nil // Older conversations retain the adapter's own settings.
	}
	if err != nil || json.Unmarshal(data, &saved) != nil {
		log.Print("cannot read conversation settings, using adapter settings")
		return sessionSettings{}, nil
	}
	if err := saved.apply(client); err != nil {
		var protocol acp.ProtocolError
		if errors.As(err, &protocol) {
			return sessionSettings{}, err
		}
		log.Print("adapter could not restore all conversation settings")
	}
	return saved, nil
}

// Called with lockOutbox after an accepted config change or prompt. Queue
// admission, failed deliveries and speculative settings must not reach disk
// as the conversation's preferences. Serialize with writer replacement.
func (s *Server) rememberSessionSettings(id string, v *writeSession) error {
	if s.writers[id] != v {
		return errWriterRetired
	}
	if s.outboxDir == "" {
		return nil
	}
	current := v.promptSettings()
	settings := sessionSettings{Model: current["model"], Effort: current["reasoning_effort"], FastMode: current["fast-mode"]}
	if settings == (sessionSettings{}) || settings == v.savedSettings {
		return nil
	}
	err := s.withOutboxIO(id, func() error {
		return savePrivate(s.settingsPath(id), settings)
	})
	if s.writers[id] != v {
		return errWriterRetired
	}
	if err == nil {
		v.savedSettings = settings
	}
	return err
}
