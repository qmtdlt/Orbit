// Package codexapp calls Codex App Server without resuming a conversation.
package codexapp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"strings"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/background"
)

var errUnknownMethod = errors.New("Codex does not support this method")

func Call(ctx context.Context, method string, params any, result any) error {
	path := os.Getenv("CODEX_PATH")
	if path == "" {
		path = "codex"
	}
	cmd := exec.CommandContext(ctx, path, "app-server")
	background.Hide(cmd)
	in, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return err
	}
	if err = cmd.Start(); err != nil {
		in.Close()
		out.Close()
		return err
	}
	defer func() {
		in.Close()
		out.Close()
		cmd.Process.Kill()
		cmd.Wait()
	}()
	stopClose := context.AfterFunc(ctx, func() { out.Close() })
	defer stopClose()
	scanner := bufio.NewScanner(out)
	scanner.Buffer(make([]byte, 4096), 4<<20)
	read := func(id int, target any) error {
		for scanner.Scan() {
			var f struct {
				ID     *int
				Result json.RawMessage
				Error  *struct {
					Code    int
					Message string
				}
			}
			if err := json.Unmarshal(scanner.Bytes(), &f); err != nil {
				return err
			}
			if f.ID == nil || *f.ID != id {
				continue
			}
			if f.Error != nil {
				if f.Error.Code == -32601 || (f.Error.Code == -32600 && strings.Contains(f.Error.Message, "unknown variant")) {
					return errUnknownMethod
				}
				return errors.New("Codex request failed")
			}
			return json.Unmarshal(f.Result, target)
		}
		return errors.New("Codex connection ended")
	}
	wire := json.NewEncoder(in)
	if err := wire.Encode(map[string]any{"method": "initialize", "id": 1, "params": map[string]any{
		"clientInfo": map[string]string{"name": "orbit", "version": "1"}, "capabilities": map[string]bool{"experimentalApi": true},
	}}); err != nil {
		return err
	}
	if err := read(1, &struct{}{}); err != nil {
		return err
	}
	if err := wire.Encode(map[string]string{"method": "initialized"}); err != nil {
		return err
	}
	request := map[string]any{"method": method, "id": 2}
	if params != nil {
		request["params"] = params
	}
	if err := wire.Encode(request); err != nil {
		return err
	}
	return read(2, result)
}
