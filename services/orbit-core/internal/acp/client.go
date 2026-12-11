// Package acp implements the sequential stdio calls used by Orbit ACP Probe.
package acp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"strconv"
	"time"
)

var ErrInvalidCursor = errors.New("invalid session read cursor")

type frame struct {
	Version string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params"`
	Result  json.RawMessage `json:"result"`
	Error   *struct {
		Code int             `json:"code"`
		Data json.RawMessage `json:"data"`
	} `json:"error"`
}

type Client struct {
	cmd       *exec.Cmd
	in        io.WriteCloser
	out       io.ReadCloser
	writer    *json.Encoder
	reader    *bufio.Scanner
	next      int
	stopClose func() bool
}

func Start(ctx context.Context, argv []string) (*Client, error) {
	if len(argv) == 0 {
		return nil, errors.New("missing agent executable")
	}
	cmd := exec.CommandContext(ctx, argv[0], argv[1:]...)
	in, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return nil, err
	}
	if err = cmd.Start(); err != nil {
		in.Close()
		out.Close()
		return nil, err
	}
	reader := bufio.NewScanner(out)
	reader.Buffer(make([]byte, 64*1024), 32<<20)
	// Closing the read handle also unblocks a stalled read if a grandchild inherited stdout.
	stopClose := context.AfterFunc(ctx, func() { out.Close() })
	return &Client{cmd: cmd, in: in, out: out, writer: json.NewEncoder(in), reader: reader, stopClose: stopClose}, nil
}

func (c *Client) Close() {
	c.stopClose()
	c.in.Close()
	c.out.Close()
	done := make(chan struct{})
	go func() { c.cmd.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		c.cmd.Process.Kill()
		<-done
	}
}

// Call consumes notifications before the response, including session history replay.
// Server-supplied text, error data and stderr can contain private conversation content.
func (c *Client) Call(method string, params any, result any, notify func(string, json.RawMessage)) error {
	c.next++
	if err := c.writer.Encode(map[string]any{"jsonrpc": "2.0", "id": c.next, "method": method, "params": params}); err != nil {
		return errors.New("stdio write failed")
	}
	for c.reader.Scan() {
		var f frame
		if json.Unmarshal(c.reader.Bytes(), &f) != nil || f.Version != "2.0" {
			return errors.New("invalid JSON-RPC frame")
		}
		if f.Method != "" {
			if len(f.ID) != 0 {
				reply := map[string]any{"jsonrpc": "2.0", "id": f.ID}
				if f.Method == "session/request_permission" {
					reply["result"] = map[string]any{"outcome": map[string]string{"outcome": "cancelled"}}
				} else {
					reply["error"] = map[string]any{"code": -32601, "message": "Client method not supported"}
				}
				if err := c.writer.Encode(reply); err != nil {
					return errors.New("client reply failed")
				}
			} else if notify != nil {
				notify(f.Method, f.Params)
			}
			continue
		}
		if string(f.ID) != strconv.Itoa(c.next) {
			return errors.New("unexpected response id")
		}
		if f.Error != nil {
			var detail struct{ Reason string }
			if f.Error.Code == -32602 && json.Unmarshal(f.Error.Data, &detail) == nil && detail.Reason == "invalid_cursor" {
				return ErrInvalidCursor
			}
			return fmt.Errorf("RPC error %d", f.Error.Code)
		}
		if len(f.Result) == 0 || f.Result[0] != '{' || json.Unmarshal(f.Result, result) != nil {
			return errors.New("invalid result")
		}
		return nil
	}
	if c.reader.Err() != nil {
		return errors.New("stdio read failed or frame exceeded 32 MiB")
	}
	return errors.New("agent closed stdout before response")
}
