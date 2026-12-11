package history

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

func projectPathKey(path string) string {
	path = filepath.Clean(path)
	if runtime.GOOS == "windows" {
		path = strings.ToLower(strings.TrimPrefix(path, `\\?\`))
	}
	return path
}

// Codex Desktop records each projectless chat's <workspace>/outputs directory.
// CLI-only installations may have no desktop state at all.
func projectlessWorkspaces() map[string]bool {
	home := os.Getenv("CODEX_HOME")
	if home == "" {
		userHome, err := os.UserHomeDir()
		if err != nil {
			return nil
		}
		home = filepath.Join(userHome, ".codex")
	}
	data, err := os.ReadFile(filepath.Join(home, ".codex-global-state.json"))
	var state map[string]json.RawMessage
	if err != nil || json.Unmarshal(data, &state) != nil {
		return nil
	}
	hidden := make(map[string]bool)
	const key = "thread-projectless-output-directories"
	for name, raw := range state {
		if name != key && !strings.HasPrefix(name, "electron-owner-value:"+key+":") {
			continue
		}
		var outputs map[string]string
		if json.Unmarshal(raw, &outputs) != nil {
			continue
		}
		for _, output := range outputs {
			output = projectPathKey(output)
			if filepath.IsAbs(output) && filepath.Base(output) == "outputs" {
				hidden[filepath.Dir(output)] = true
			}
		}
	}
	// Keep a workspace if the user subsequently added it as an actual project.
	var projects map[string]struct{ RootPaths []string }
	if json.Unmarshal(state["local-projects"], &projects) == nil {
		for _, project := range projects {
			for _, root := range project.RootPaths {
				delete(hidden, projectPathKey(root))
			}
		}
	}
	return hidden
}
