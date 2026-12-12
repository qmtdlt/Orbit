package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAntigravityWindowsDiscovery(t *testing.T) {
	root := t.TempDir()
	t.Setenv("LOCALAPPDATA", filepath.Join(root, "Local AppData"))
	t.Setenv("USERPROFILE", root)
	t.Setenv("PATH", filepath.Join(root, "tools"))
	t.Setenv("PATHEXT", ".EXE")
	t.Setenv("NoDefaultCurrentDirectoryInExePath", "1")

	install := func(dir string) string {
		t.Helper()
		if err := os.MkdirAll(dir, 0755); err != nil {
			t.Fatal(err)
		}
		path := filepath.Join(dir, "agy.exe")
		if err := os.WriteFile(path, nil, 0755); err != nil {
			t.Fatal(err)
		}
		return path
	}
	check := func(option, want string) {
		t.Helper()
		if got, err := antigravityPath(option); err != nil || got != want {
			t.Fatalf("antigravityPath(%q) = %q, %v, want %q", option, got, err, want)
		}
	}

	check("auto", "")
	local := install(filepath.Join(os.Getenv("LOCALAPPDATA"), "agy", "bin"))
	check("auto", local)
	check("off", "")
	onPath := install(os.Getenv("PATH"))
	check("auto", onPath)
	check(local, local)
}
