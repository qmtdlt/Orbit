package core

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/background"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

const (
	gitListLimit = 4 << 20
	gitFileLimit = 512 << 10
	gitFileCount = 1000
)

type gitSelection struct {
	Path    string `json:"path"`
	Section string `json:"section"`
}

type gitFile struct {
	gitSelection
	Status  string `json:"status"`
	Added   int    `json:"added"`
	Removed int    `json:"removed"`
	Note    string `json:"note,omitempty"`
}

type gitListing struct {
	Branch  string    `json:"branch"`
	Files   []gitFile `json:"files"`
	Partial bool      `json:"partial,omitempty"`
}

type gitPreview struct {
	Diff string `json:"diff"`
	Note string `json:"note,omitempty"`
}

func (s *Server) gitChanges(w http.ResponseWriter, r *http.Request) {
	var selection gitSelection
	device, ok := s.authorized(w, r)
	if !ok || !readBody(w, r, &selection, 32<<10) {
		return
	}
	if selection != (gitSelection{}) && (!validGitPath(selection.Path) ||
		(selection.Section != "staged" && selection.Section != "unstaged" && selection.Section != "untracked")) {
		problem(w, 400, "请选择项目中的更改文件")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	if !waitForSlot(ctx, s.gitSlots, w) {
		return
	}
	defer func() { <-s.gitSlots }()

	id := r.PathValue("id")
	var catalog *history.Catalog
	var err error
	if dual, ok := s.archive.(*history.Agents); ok {
		catalog, err = dual.ProjectCatalog(ctx, id)
	} else {
		catalog, err = s.archive.Catalog(ctx)
	}
	if err != nil {
		problem(w, 503, "读取项目目录失败，请重试")
		return
	}
	for _, project := range catalog.Projects {
		if project.ID != id || !hostFolder(project.Path) {
			continue
		}
		repo := gitRepo{ctx: ctx, dir: project.Path}
		result, err := repo.changes(selection)
		if current, ok := s.authorized(w, r); !ok {
			return
		} else if current.Grant != device.Grant {
			problem(w, 403, "授权已更新，请重新打开项目")
			return
		}
		switch {
		case ctx.Err() != nil:
			problem(w, 504, "读取 Git 更改超时，请稍后重试")
		case errors.Is(err, exec.ErrNotFound):
			problem(w, 503, "项目所在电脑未找到 Git")
		case errors.Is(err, errGitLimit):
			problem(w, 413, "更改列表过大，请在项目所在电脑查看")
		case errors.Is(err, errGitMissing):
			problem(w, 409, "文件状态已变化，请刷新更改列表")
		case errors.Is(err, errGitWorkTree):
			problem(w, 422, "当前项目不在 Git 工作区内，或电脑无法访问该仓库")
		case err != nil:
			problem(w, 503, "无法读取 Git 更改，请检查项目所在电脑的仓库状态")
		default:
			send(w, 200, result)
		}
		return
	}
	problem(w, 404, "找不到当前项目")
}

var (
	errGitLimit    = errors.New("git output too large")
	errGitMissing  = errors.New("git change no longer present")
	errGitWorkTree = errors.New("not a working tree")
)

type gitRepo struct {
	ctx       context.Context
	dir       string
	overrides []string
}

func gitCommand(ctx context.Context, dir string, args ...string) *exec.Cmd {
	// Never inherit a developer shell's GIT_DIR, index, pathspec or diff overrides.
	cmd := exec.CommandContext(ctx, "git", args...)
	background.Hide(cmd)
	cmd.Dir = dir
	for _, entry := range cmd.Environ() {
		if len(entry) < 4 || !strings.EqualFold(entry[:4], "GIT_") {
			cmd.Env = append(cmd.Env, entry)
		}
	}
	cmd.Env = append(cmd.Env, "LC_ALL=C", "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1", "GIT_ALLOW_PROTOCOL=")
	return cmd
}

func (g gitRepo) run(limit int, args ...string) (string, error) {
	opts := []string{"--no-pager", "--no-optional-locks", "--literal-pathspecs",
		"-c", "core.fsmonitor=false", "-c", "diff.autoRefreshIndex=false",
		"-c", "core.quotePath=false", "-c", "color.ui=false"}
	opts = append(opts, g.overrides...)
	cmd := gitCommand(g.ctx, g.dir, append(opts, args...)...)
	out, err := cmd.StdoutPipe()
	if err != nil {
		return "", err
	}
	if err = cmd.Start(); err != nil {
		return "", err
	}
	// A helper process may inherit the pipe and outlive Git on cancellation.
	stop := context.AfterFunc(g.ctx, func() { _ = out.Close() })
	defer stop()
	data, err := io.ReadAll(io.LimitReader(out, int64(limit)+1))
	if len(data) > limit || err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		if err != nil {
			return "", err
		}
		return "", errGitLimit
	}
	if err = cmd.Wait(); err != nil {
		return "", err
	}
	return string(data), nil
}

func validGitPath(path string) bool {
	return path != "." && filepath.IsLocal(path) && filepath.ToSlash(filepath.Clean(path)) == path &&
		!strings.ContainsAny(path, ":\x00") && utf8.ValidString(path)
}

func (g gitRepo) changes(selection gitSelection) (any, error) {
	// Porcelain paths are always repository-relative, including when an Orbit
	// project is only a subdirectory. Restrict both commands and output to it.
	root, err := g.run(32<<10, "rev-parse", "--is-inside-work-tree", "--show-prefix")
	if err != nil && !errors.Is(err, exec.ErrNotFound) {
		return nil, errGitWorkTree
	}
	if err != nil {
		return nil, err
	}
	prefix, ok := strings.CutPrefix(root, "true\n")
	if !ok {
		return nil, errGitWorkTree
	}
	prefix = strings.TrimSuffix(prefix, "\n")
	// Even status can start external clean/process drivers when it compares
	// working files. Only inspect config names and override them for this read.
	keys, err := g.run(gitListLimit, "config", "--null", "--name-only", "--list")
	if err != nil {
		return nil, err
	}
	for key := range strings.SplitSeq(keys, "\x00") {
		if !strings.HasPrefix(key, "filter.") {
			continue
		}
		if strings.Contains(key, "=") {
			return nil, errors.New("invalid filter config name")
		}
		switch key[strings.LastIndexByte(key, '.')+1:] {
		case "clean", "process":
			g.overrides = append(g.overrides, "-c", key+"=")
		case "required":
			g.overrides = append(g.overrides, "-c", key+"=false")
		}
	}
	path := selection.Path
	if path == "" {
		path = "."
	}
	status, err := g.run(gitListLimit, "status", "--porcelain=v2", "-z", "--branch", "--no-ahead-behind",
		"--no-renames", "--untracked-files=all", "--ignore-submodules=dirty", "--", path)
	if err != nil {
		return nil, err
	}
	list := parseGitStatus(status, prefix)
	if selection.Path != "" {
		// Recheck the exact stage and file before every preview. In particular
		// an ignored or clean file must never be readable as an untracked file.
		for _, file := range list.Files {
			if file.gitSelection == selection {
				return g.preview(file)
			}
		}
		return nil, errGitMissing
	}
	if err := g.countLines(&list); err != nil {
		return nil, err
	}
	return list, nil
}

func parseGitStatus(data, prefix string) gitListing {
	list := gitListing{Files: []gitFile{}}
	var oid string
	for record := range strings.SplitSeq(data, "\x00") {
		if record == "" {
			continue
		}
		if strings.HasPrefix(record, "# ") {
			if head, ok := strings.CutPrefix(record, "# branch.head "); ok {
				list.Branch = head
			}
			if id, ok := strings.CutPrefix(record, "# branch.oid "); ok {
				oid = id
			}
			continue
		}
		if len(list.Files) >= gitFileCount {
			list.Partial = true
			break
		}
		// Git porcelain v2 ordinary, unmerged and untracked records. Split
		// only the fixed fields: the remaining path may contain whitespace.
		fields := map[byte]int{'1': 9, 'u': 11, '?': 2}[record[0]]
		parts := strings.SplitN(record, " ", fields)
		if fields == 0 || len(parts) != fields {
			list.Partial = true
			continue
		}
		name, ok := strings.CutPrefix(parts[fields-1], prefix)
		if !ok || !validGitPath(name) {
			list.Partial = true
			continue
		}
		add := func(section, status string) {
			if len(list.Files) >= gitFileCount {
				list.Partial = true
				return
			}
			list.Files = append(list.Files, gitFile{gitSelection: gitSelection{name, section}, Status: status})
		}
		switch {
		case record[0] == '?':
			add("untracked", "?")
		case record[0] == 'u':
			add("unstaged", "U")
		case len(parts[1]) == 2:
			if parts[1][0] != '.' {
				add("staged", parts[1][:1])
			}
			if parts[1][1] != '.' {
				add("unstaged", parts[1][1:])
			}
		}
	}
	if list.Branch == "(detached)" && len(oid) >= 8 {
		list.Branch = "HEAD · " + oid[:8]
	}
	return list
}

func (g gitRepo) diff(section, name string, stats bool) (string, error) {
	args := []string{"diff", "--relative", "--no-color", "--no-ext-diff", "--no-textconv",
		"--no-renames", "--ignore-submodules=dirty", "--submodule=short"}
	if section == "staged" {
		args = append(args, "--cached")
	}
	limit := gitFileLimit
	if stats {
		args = append(args, "--numstat", "-z")
		limit = gitListLimit
	} else {
		args = append(args, "--patch", "--unified=3")
	}
	return g.run(limit, append(args, "--", name)...)
}

func (g gitRepo) countLines(list *gitListing) error {
	// Bound total untracked reads as well as individual file previews.
	budget := 8 << 20
	sections := make(map[string]map[string]*gitFile)
	for i := range list.Files {
		file := &list.Files[i]
		switch {
		case file.Status == "U":
			file.Note = "冲突"
		case file.Section == "untracked":
			if budget <= 0 || g.ctx.Err() != nil {
				file.Note = "未统计"
				continue
			}
			data, note := g.untracked(file.Path, min(budget, gitFileLimit))
			budget -= len(data)
			file.Note = note
			if note == "" {
				file.Added = gitLineCount(data)
			}
		default:
			if sections[file.Section] == nil {
				sections[file.Section] = make(map[string]*gitFile)
			}
			sections[file.Section][file.Path] = file
			file.Note = "未统计"
		}
	}
	for section, files := range sections {
		stats, err := g.diff(section, ".", true)
		if err != nil {
			return err
		}
		for row := range strings.SplitSeq(stats, "\x00") {
			parts := strings.SplitN(row, "\t", 3)
			if len(parts) != 3 {
				continue
			}
			file := files[parts[2]]
			if file == nil {
				continue
			}
			if parts[0] == "-" {
				file.Note = "二进制"
				continue
			}
			add, e1 := strconv.Atoi(parts[0])
			del, e2 := strconv.Atoi(parts[1])
			if e1 == nil && e2 == nil {
				file.Added, file.Removed, file.Note = add, del, ""
			}
		}
	}
	return nil
}

func gitLineCount(data []byte) int {
	n := bytes.Count(data, []byte{'\n'})
	if len(data) > 0 && data[len(data)-1] != '\n' {
		n++
	}
	return n
}

func (g gitRepo) untracked(path string, limit int) ([]byte, string) {
	data, err := readProjectFile(g.dir, filepath.FromSlash(path), int64(limit))
	switch {
	case errors.Is(err, errPreviewTooLarge):
		if limit < gitFileLimit {
			return nil, "未统计"
		}
		return nil, "大文件"
	case err != nil:
		return nil, "无法预览"
	case bytes.IndexByte(data, 0) >= 0 || !utf8.Valid(data):
		return data, "二进制"
	}
	return data, ""
}

func (g gitRepo) preview(file gitFile) (gitPreview, error) {
	if file.Section == "untracked" {
		data, note := g.untracked(file.Path, gitFileLimit)
		if note != "" {
			return gitPreview{Note: note}, nil
		}
		if len(data) == 0 {
			return gitPreview{Note: "空文件"}, nil
		}
		header := "@@ -0,0 +1," + strconv.Itoa(gitLineCount(data)) + " @@\n"
		patch := "+" + strings.ReplaceAll(strings.TrimSuffix(string(data), "\n"), "\n", "\n+")
		return gitPreview{Diff: header + patch}, nil
	}
	diff, err := g.diff(file.Section, file.Path, false)
	if errors.Is(err, errGitLimit) {
		return gitPreview{Note: "大文件"}, nil
	}
	if err != nil {
		return gitPreview{}, err
	}
	if diff == "" {
		return gitPreview{}, errGitMissing
	}
	if strings.ContainsRune(diff, 0) || !utf8.ValidString(diff) {
		return gitPreview{Note: "二进制"}, nil
	}
	return gitPreview{Diff: diff}, nil
}
