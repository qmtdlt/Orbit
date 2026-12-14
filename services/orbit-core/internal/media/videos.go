package media

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	VideoChunkBytes = 1 << 20
	MaxVideoBytes   = 512_000_000
)

type Video struct {
	ID   string `json:"id"`
	Size int64  `json:"size"`
}

func (v Video) Valid() bool {
	if v.Size <= 0 || v.Size > MaxVideoBytes || len(v.ID) != sha256.Size*2 || strings.ToLower(v.ID) != v.ID {
		return false
	}
	_, err := hex.DecodeString(v.ID)
	return err == nil
}

func videoExtension(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".mp4", ".mov", ".m4v", ".webm":
		return true
	}
	return false
}

var ErrVideoMismatch = errors.New("视频不完整或校验失败，请重试")

// A staging name binds the upload to the outbox (device, grant and session).
// Never use an incoming file name as a path or let a probe read a shared cache.
func (s Store) videoStage(scope string, v Video) string {
	return filepath.Join(string(s), "video-uploads", ID([]byte(fmt.Sprintf("%s/%s/%d", scope, v.ID, v.Size)))+".part")
}

// Serialize append, recovery and promotion without holding Core's writer lock.
var videoLocks [64]sync.Mutex

func videoLock(stage string) *sync.Mutex {
	return &videoLocks[filepath.Base(stage)[0]%64]
}

// A zero-length request queries the next byte after a lost reply or restart.
func (s Store) VideoChunk(scope string, video Video, offset int64, data []byte) (int64, error) {
	if !video.Valid() || offset < 0 || offset > video.Size || len(data) > VideoChunkBytes || int64(len(data)) > video.Size-offset {
		return 0, os.ErrInvalid
	}
	stage := s.videoStage(scope, video)
	lock := videoLock(stage)
	lock.Lock()
	defer lock.Unlock()
	var next int64
	info, err := os.Lstat(stage)
	if err == nil {
		if !info.Mode().IsRegular() || info.Size() > video.Size {
			return 0, os.ErrInvalid
		}
		next = info.Size()
	} else if !os.IsNotExist(err) {
		return 0, err
	}
	if len(data) == 0 || offset != next {
		return next, nil
	}
	if err := os.MkdirAll(filepath.Dir(stage), 0700); err != nil {
		return 0, err
	}
	flags := os.O_WRONLY | os.O_APPEND
	if info == nil {
		flags |= os.O_CREATE | os.O_EXCL
	}
	f, err := os.OpenFile(stage, flags, 0600)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	if actual, err := f.Stat(); err != nil || !actual.Mode().IsRegular() || actual.Size() != next || (info != nil && !os.SameFile(info, actual)) {
		return 0, os.ErrInvalid
	}
	if _, err := f.Write(data); err != nil {
		return 0, err
	}
	return next + int64(len(data)), nil
}

func verifyVideo(src *os.File, dst io.Writer, v Video) error {
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(h, dst), io.LimitReader(src, v.Size+1))
	if err != nil {
		return err
	}
	if n != v.Size || hex.EncodeToString(h.Sum(nil)) != v.ID {
		return ErrVideoMismatch
	}
	return nil
}

// Publish only a complete file. Until then it cannot be referenced by a turn.
func (s Store) AcceptVideo(session, scope string, ref FileRef) error {
	v := Video{ID: ref.ID, Size: ref.VideoSize}
	if !v.Valid() || !videoExtension(ref.Name) {
		return os.ErrInvalid
	}
	stage := s.videoStage(scope, v)
	lock := videoLock(stage)
	lock.Lock()
	defer lock.Unlock()
	info, err := os.Lstat(stage)
	if err != nil || !info.Mode().IsRegular() || info.Size() != v.Size {
		return ErrVideoMismatch
	}
	f, err := os.OpenFile(stage, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	if actual, err := f.Stat(); err != nil || !os.SameFile(info, actual) {
		f.Close()
		return os.ErrInvalid
	}
	if err = verifyVideo(f, io.Discard, v); err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		if errors.Is(err, ErrVideoMismatch) {
			_ = os.Remove(stage)
		}
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	target, err := s.filePath(session, ref)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
		return err
	}
	return os.Rename(stage, target)
}

func (s Store) copyVideo(session string, ref FileRef, target string) error {
	f, err := s.openFile(session, ref, MaxVideoBytes)
	if err != nil {
		return err
	}
	defer f.Close()
	return atomicWrite(target, func(out *os.File) error {
		return verifyVideo(f, out, Video{ID: ref.ID, Size: ref.VideoSize})
	})
}

// Queue edits read bounded ranges. The client verifies the entire file
// against the original digest before it withdraws the queue entry.
func (s Store) ReadVideoChunk(session string, ref FileRef, offset int64) ([]byte, error) {
	if offset < 0 || offset >= ref.VideoSize || ref.VideoSize > MaxVideoBytes {
		return nil, os.ErrInvalid
	}
	f, err := s.openFile(session, ref, MaxVideoBytes)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	buf := make([]byte, min(VideoChunkBytes, ref.VideoSize-offset))
	_, err = f.ReadAt(buf, offset)
	return buf, err
}

func (s Store) PruneVideoUploads() {
	dir := filepath.Join(string(s), "video-uploads")
	entries, _ := os.ReadDir(dir)
	for _, entry := range entries {
		if !strings.HasSuffix(entry.Name(), ".part") {
			continue
		}
		stage := filepath.Join(dir, entry.Name())
		lock := videoLock(stage)
		lock.Lock()
		if info, err := os.Lstat(stage); err == nil && info.Mode().IsRegular() && time.Since(info.ModTime()) > 24*time.Hour {
			_ = os.Remove(stage)
		}
		lock.Unlock()
	}
}
