package core

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestGitStatusPathsAndStages(t *testing.T) {
	const status = "# branch.oid 0123456789abcdef\x00# branch.head (detached)\x00" +
		"1 MM N... 100644 100644 100644 abc def src/ 文 件.txt\x00" +
		"u UU N... 100644 100644 100644 100644 abc def 123 src/conflict\x00" +
		"? src/untracked\x00? elsewhere/file\x00"
	got := parseGitStatus(status, "src/")
	if got.Branch != "HEAD · 01234567" || len(got.Files) != 4 || !got.Partial {
		t.Fatalf("unexpected list: %+v", got)
	}
	if got.Files[0].Path != " 文 件.txt" || got.Files[0].Section != "staged" ||
		got.Files[1].Section != "unstaged" || got.Files[2].Status != "U" || got.Files[3].Section != "untracked" {
		t.Fatalf("unexpected sections: %+v", got.Files)
	}
	for _, path := range []string{"", ".", "../secret", "sub/../secret", "/tmp/file", ":(glob)*", "a\x00b", "C:/file"} {
		if validGitPath(path) {
			t.Errorf("accepted %q", path)
		}
	}
	large := parseGitStatus(strings.Repeat("? a\x00", gitFileCount-1)+"1 MM N... 100644 100644 100644 abc def last\x00", "")
	if !large.Partial || len(large.Files) != gitFileCount {
		t.Fatalf("unexpected truncation: %d", len(large.Files))
	}
}

func TestGitChangesProject(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("requires Git")
	}
	root := t.TempDir()
	project := filepath.Join(root, "project")
	if err := os.Mkdir(project, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", t.TempDir())
	git := func(args ...string) {
		t.Helper()
		cmd := gitCommand(t.Context(), root, args...)
		cmd.Env = append(cmd.Env, "GIT_CONFIG_GLOBAL="+os.DevNull, "GIT_CONFIG_NOSYSTEM=1")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	write := func(name, text string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(project, name), []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	git("init", "-q")
	git("symbolic-ref", "HEAD", "refs/heads/main")
	const name = "有 空格[1].txt"
	write(name, "old\n")
	write("remove", "remove\n")
	write("clean", "unchanged\n")
	write(".gitignore", "ignored\n")
	write(".gitattributes", "*.txt filter=orbit-test\n")
	git("add", "project")
	git("-c", "user.name=Orbit", "-c", "user.email=orbit@example.org", "commit", "-q", "-m", "initial")

	const origin = "https://orbit.test"
	s, err := New(previewCatalog{root: project}, filepath.Join(t.TempDir(), "devices.json"), origin, "localhost")
	if err != nil {
		t.Fatal(err)
	}
	token, device, ok := s.p.claim(s.p.inviteNew(), "desktop")
	if !ok || s.p.decide(device.ID, true) != nil {
		t.Fatal("pair")
	}
	handler := s.Public()
	check := func(id, ticket string, body any, expected int, result any) {
		t.Helper()
		data, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest("POST", origin+"/v1/projects/"+id+"/git-changes", bytes.NewReader(data))
		req.Header.Set("Origin", origin)
		req.AddCookie(&http.Cookie{Name: cookieName, Value: ticket})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != expected {
			t.Fatalf("%v: expected %d got %d %s", body, expected, w.Code, w.Body.String())
		}
		if result != nil {
			if err := json.Unmarshal(w.Body.Bytes(), result); err != nil {
				t.Fatal(err)
			}
		}
	}
	check("game", "", struct{}{}, 401, nil)
	check("game", token, struct{}{}, 403, nil)
	if err := s.p.allowPrompt(device.ID, true); err != nil {
		t.Fatal(err)
	}
	check("other", token, struct{}{}, 404, nil)
	check("game", token, gitSelection{"../outside", "untracked"}, 400, nil)
	check("game", token, gitSelection{name, "arbitrary"}, 400, nil)
	var clean gitListing
	check("game", token, struct{}{}, 200, &clean)
	if clean.Branch != "main" || len(clean.Files) != 0 || clean.Files == nil {
		t.Fatalf("clean: %+v", clean)
	}
	write(name, "index\n")
	git("add", "project")
	git("config", "filter.orbit-test.clean", "nonexistent-orbit-test-filter")
	git("config", "filter.orbit-test.required", "true")
	write(name, "index\nworking\n")
	if err := os.Remove(filepath.Join(project, "remove")); err != nil {
		t.Fatal(err)
	}
	write("ignored", "ignored\n")
	write("new", "first\nsecond")
	write("binary", "a\x00b")
	write("large", strings.Repeat("x", gitFileLimit+1))
	outside := filepath.Join(root, "outside")
	if err := os.WriteFile(outside, []byte("private"), 0600); err != nil {
		t.Fatal(err)
	}
	link := os.Symlink(outside, filepath.Join(project, "link")) == nil
	// The service must not inherit repository redirection from its parent.
	t.Setenv("GIT_DIR", t.TempDir())
	var list gitListing
	check("game", token, struct{}{}, 200, &list)
	files := map[gitSelection]gitFile{}
	for _, file := range list.Files {
		files[file.gitSelection] = file
	}
	staged := files[gitSelection{name, "staged"}]
	unstaged := files[gitSelection{name, "unstaged"}]
	expected := 6
	if link {
		expected++
		var preview gitPreview
		check("game", token, gitSelection{"link", "untracked"}, 200, &preview)
		if preview.Diff != "" || preview.Note == "" {
			t.Fatal("followed an untracked symlink")
		}
	}
	if list.Partial || len(files) != expected || staged.Added != 1 || staged.Removed != 1 ||
		unstaged.Added != 1 || unstaged.Removed != 0 ||
		files[gitSelection{"remove", "unstaged"}].Removed != 1 ||
		files[gitSelection{"new", "untracked"}].Added != 2 ||
		files[gitSelection{"binary", "untracked"}].Note != "二进制" ||
		files[gitSelection{"large", "untracked"}].Note != "大文件" {
		t.Fatalf("unexpected changes: %+v", list)
	}
	for selection, want := range map[gitSelection]string{
		{name, "staged"}:     "-old\n+index",
		{name, "unstaged"}:   "+working",
		{"new", "untracked"}: "+first\n+second",
	} {
		var result gitPreview
		check("game", token, selection, 200, &result)
		if !strings.Contains(result.Diff, want) {
			t.Fatalf("%v: %q", selection, result.Diff)
		}
	}
	for _, path := range []string{"ignored", "clean", name, "*", "missing"} {
		check("game", token, gitSelection{path, "untracked"}, 409, nil)
	}
	write(name, "index\n")
	check("game", token, gitSelection{name, "unstaged"}, 409, nil)
}
