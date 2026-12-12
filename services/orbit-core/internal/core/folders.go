package core

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/history"
)

type folder struct {
	Name string `json:"name"`
	Path string `json:"path"`
}

type folderListing struct {
	Path       string   `json:"path"`
	Parent     string   `json:"parent,omitempty"`
	ShowDrives bool     `json:"showDrives,omitempty"`
	Folders    []folder `json:"folders"`
}

func hostFolder(path string) bool {
	if !filepath.IsAbs(path) {
		return false
	}
	// Browse local drive paths on Windows. UNC and device paths have different
	// network and device access semantics.
	if runtime.GOOS == "windows" && len(filepath.VolumeName(path)) != 2 {
		return false
	}
	return true
}

func directoryListing(path string) (folderListing, error) {
	if !hostFolder(path) {
		return folderListing{}, os.ErrInvalid
	}
	path = filepath.Clean(path)
	entries, err := os.ReadDir(path)
	if err != nil {
		return folderListing{}, err
	}
	list := folderListing{Path: path, Folders: []folder{}}
	if parent := filepath.Dir(path); parent != path {
		list.Parent = parent
	} else {
		list.ShowDrives = runtime.GOOS == "windows"
	}
	for _, entry := range entries {
		child := filepath.Join(path, entry.Name())
		isDir := entry.IsDir()
		if entry.Type()&os.ModeSymlink != 0 {
			info, err := os.Stat(child)
			isDir = err == nil && info.IsDir()
		}
		if isDir {
			list.Folders = append(list.Folders, folder{entry.Name(), child})
		}
	}
	return list, nil
}

func (s *Server) browseFolders(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Path, Near string
		Drives     bool
	}
	if _, ok := s.authorized(w, r); !ok || !readBody(w, r, &in, 128<<10) {
		return
	}
	var list folderListing
	var err error
	switch {
	case in.Drives && runtime.GOOS == "windows":
		list.Folders = []folder{}
		for drive := 'A'; drive <= 'Z'; drive++ {
			root := string(drive) + `:\`
			if info, err := os.Stat(root); err == nil && info.IsDir() {
				list.Folders = append(list.Folders, folder{root, root})
			}
		}
	case in.Path != "":
		list, err = directoryListing(in.Path)
	default:
		if hostFolder(in.Near) {
			list, err = directoryListing(filepath.Dir(in.Near))
		}
		if list.Path == "" {
			var home string
			home, err = os.UserHomeDir()
			if err == nil {
				list, err = directoryListing(home)
			}
		}
	}
	if err != nil {
		problem(w, 400, "无法读取此文件夹，请检查电脑上的路径和访问权限")
		return
	}
	if _, ok := s.authorized(w, r); ok {
		send(w, 200, list)
	}
}

func (s *Server) addProject(w http.ResponseWriter, r *http.Request) {
	var in struct{ Agent, Path string }
	if _, ok := s.authorized(w, r); !ok || !readBody(w, r, &in, 128<<10) {
		return
	}
	_, dual := s.archive.(*history.Agents)
	if in.Agent != "Codex" && !(dual && in.Agent == "Antigravity") {
		problem(w, 400, "这台电脑未启用所选助手")
		return
	}
	if !hostFolder(in.Path) {
		problem(w, 400, "请选择电脑上的文件夹")
		return
	}
	path := filepath.Clean(in.Path)
	info, err := os.Stat(path)
	if err != nil || !info.IsDir() {
		problem(w, 400, "文件夹不存在或无法访问")
		return
	}
	f, err := os.Open(path)
	if err == nil {
		_, err = f.Readdirnames(1)
		f.Close()
	}
	if err != nil && !errors.Is(err, io.EOF) {
		problem(w, 403, "电脑没有读取此文件夹的权限")
		return
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	project, err := s.projects.Add(path, in.Agent == "Antigravity")
	if err != nil {
		problem(w, 500, "项目未能保存到这台电脑，请重试")
		return
	}
	send(w, 200, project)
}

func (s *Server) removeProject(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.authorized(w, r); !ok || !body(w, r, &struct{}{}) {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 100*time.Second)
	defer cancel()
	if !waitForSlot(ctx, s.catalogSlots, w) {
		return
	}
	defer func() { <-s.catalogSlots }()
	catalog, err := s.archive.Catalog(ctx)
	if err != nil {
		archiveProblem(w, ctx, "catalog", err, "读取项目列表失败，请重试")
		return
	}
	id := r.PathValue("id")
	if !slices.ContainsFunc(catalog.Projects, func(p history.Project) bool { return p.ID == id }) {
		problem(w, 404, "找不到该项目")
		return
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	if _, ok := s.authorized(w, r); !ok {
		return
	}
	if err := s.projects.Remove(id); err != nil {
		problem(w, 500, "未能从项目列表移除，请重试")
		return
	}
	send(w, 200, true)
}
