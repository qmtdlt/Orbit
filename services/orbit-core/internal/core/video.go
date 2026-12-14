package core

import (
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/media"
)

func videoScope(boxPath string, index int) string {
	return boxPath + "/" + strconv.Itoa(index)
}

func (s *Server) uploadVideo(w http.ResponseWriter, r *http.Request) {
	if strings.HasPrefix(r.PathValue("sid"), "agy-") || r.Header.Get("Content-Type") != "application/octet-stream" {
		problem(w, 400, "仅支持向 Codex 上传视频")
		return
	}
	size, sizeErr := strconv.ParseInt(r.Header.Get("X-Orbit-Size"), 10, 64)
	offset, offsetErr := strconv.ParseInt(r.Header.Get("X-Orbit-Offset"), 10, 64)
	index, indexErr := strconv.Atoi(r.Header.Get("X-Orbit-Index"))
	video := media.Video{ID: r.Header.Get("X-Orbit-SHA256"), Size: size}
	if sizeErr != nil || offsetErr != nil || indexErr != nil || index < 0 || index >= maxChatAttachmentCount ||
		!video.Valid() || offset < 0 || offset > size {
		problem(w, 400, "视频上传参数无效")
		return
	}
	lease := r.Header.Get("X-Orbit-Lease")
	s.writeMu.Lock()
	v := s.owned(w, r, lease)
	if v == nil {
		s.writeMu.Unlock()
		return
	}
	v.pendingWrites++
	scope := videoScope(v.box.path, index)
	s.writeMu.Unlock()
	defer s.finishPendingWrite(v)

	_ = http.NewResponseController(w).SetReadDeadline(time.Now().Add(90 * time.Second))
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, media.VideoChunkBytes))
	if err != nil || int64(len(data)) > size-offset {
		problem(w, 413, "视频分块无效，请重试")
		return
	}
	s.writeMu.Lock()
	current := s.owned(w, r, lease)
	s.writeMu.Unlock()
	if current != v {
		return
	}
	if len(data) == 0 {
		s.media.PruneVideoUploads()
	}
	next, err := s.media.VideoChunk(scope, video, offset, data)
	if err != nil {
		problem(w, 507, "电脑无法写入视频，请检查可用空间")
		return
	}
	send(w, 200, map[string]int64{"offset": next})
}
