// Package acp implements the sequential stdio calls used by Orbit ACP Probe.
package acp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strconv"
	"sync"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/background"
)

var ErrSessionUnavailable = errors.New("session was removed or archived")
var ErrInvalidCursor = errors.New("invalid session read cursor")
var ErrActiveWriter = errors.New("session has an active writer")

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
	// Negotiated once, before the writer is published.
	CanFork     bool
	GoalActions []string
	listener    *v1Listener
	permissions permissions
	cmd         *exec.Cmd
	in          io.WriteCloser
	out         io.ReadCloser
	writer      *json.Encoder
	writeMu     sync.Mutex
	reader      *bufio.Scanner
	next        int
	stopClose   func() bool
	done        chan struct{}
}

func Start(ctx context.Context, argv []string) (*Client, error) {
	if len(argv) == 0 {
		return nil, errors.New("missing agent executable")
	}
	cmd := exec.CommandContext(ctx, argv[0], argv[1:]...)
	background.Hide(cmd)
	configureProcess(cmd)
	in, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	// Wait may run while the last response is still being read. Own the read
	// end ourselves so exec.Wait cannot close it before the scanner drains it.
	out, childOut, err := os.Pipe()
	if err != nil {
		in.Close()
		return nil, err
	}
	cmd.Stdout = childOut
	err = cmd.Start()
	childOut.Close()
	if err != nil {
		in.Close()
		out.Close()
		return nil, err
	}
	reader := bufio.NewScanner(out)
	reader.Buffer(make([]byte, 64*1024), 32<<20)
	// Closing the read handle also unblocks a stalled read if a grandchild inherited stdout.
	stopClose := context.AfterFunc(ctx, func() { out.Close() })
	done := make(chan struct{})
	go func() { cmd.Wait(); close(done) }()
	return &Client{cmd: cmd, in: in, out: out, writer: json.NewEncoder(in), reader: reader, stopClose: stopClose, done: done}, nil
}

func (c *Client) Done() <-chan struct{} { return c.done }

type v1Listener struct {
	incoming chan frame
	applied  chan struct{}
	mu       sync.Mutex
	notify   func(string, json.RawMessage)
	sending  bool
	queued   []frame
	size     int
}

// A retained ACP v1 writer can receive available_commands_update after
// session/new. At most one method at a time awaits a response.
func (c *Client) StartListening(notify func(string, json.RawMessage)) {
	l := &v1Listener{incoming: make(chan frame, 1), applied: make(chan struct{}, 1), notify: notify}
	c.listener = l
	go func() {
		defer close(l.incoming)
		defer c.in.Close()
		for {
			f, err := c.nextResponse(func(method string, p json.RawMessage) {
				l.mu.Lock()
				defer l.mu.Unlock()
				// Keep draining stdout during large writes. Defer callbacks
				// until the on-sent hook publishes the local prompt row.
				if l.sending {
					l.size += len(method) + len(p) + 128
					if l.size > 32<<20 {
						c.out.Close()
						return
					}
					l.queued = append(l.queued, frame{Method: method, Params: p})
					return
				}
				notify(method, p)
			})
			if err != nil {
				return
			}
			// Publish even if the adapter has exited. Commit the result
			// before processing later mode or transcript notifications.
			l.incoming <- f
			select {
			case <-l.applied:
			case <-c.done:
				return
			}
		}
	}()
}

func (c *Client) callListening(method string, params, result any, sent func()) (func(), error) {
	l := c.listener
	c.next++
	l.mu.Lock()
	l.sending = sent != nil
	l.mu.Unlock()
	err := c.request(method, params)
	l.mu.Lock()
	if err == nil && sent != nil {
		sent()
	}
	for _, event := range l.queued {
		l.notify(event.Method, event.Params)
	}
	l.sending, l.queued, l.size = false, nil, 0
	l.mu.Unlock()
	if err != nil {
		return func() {}, err
	}
	f, ok := <-l.incoming
	if !ok {
		return func() {}, ProtocolError("writer disconnected")
	}
	return func() { l.applied <- struct{}{} }, c.decode(f, result)
}

func (c *Client) Close() {
	c.stopClose()
	c.in.Close()
	c.out.Close()
	select {
	case <-c.done:
	case <-time.After(3 * time.Second):
		c.cmd.Cancel()
		<-c.done
	}
}

// Call consumes notifications before the response, including session history replay.
// Server-supplied text, error data and stderr can contain private conversation content.
func (c *Client) Call(method string, params any, result any, notify func(string, json.RawMessage)) error {
	applied, err := c.CallWithSent(method, params, result, notify, nil)
	applied()
	return err
}

// Publish a cancellable v1 turn only after its request is on the pipe. The
// caller must invoke the returned function after applying the result.
func (c *Client) CallWithSent(method string, params any, result any, notify func(string, json.RawMessage), sent func()) (func(), error) {
	// A retained v1 writer also receives announcements while idle. Keep
	// notifications behind the on-sent callback until its turn is visible.
	if c.listener != nil {
		return c.callListening(method, params, result, sent)
	}
	c.next++
	if err := c.request(method, params); err != nil {
		return func() {}, err
	}
	if sent != nil {
		sent()
	}
	f, err := c.nextResponse(notify)
	if err != nil {
		return func() {}, err
	}
	return func() {}, c.decode(f, result)
}

// A notification shares the write lock but never consumes a request ID or response.
func (c *Client) CancelSession(session string) error {
	return c.write(map[string]any{"jsonrpc": "2.0", "method": "session/cancel", "params": map[string]string{"sessionId": session}})
}

func (c *Client) write(v any) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if c.writer.Encode(v) != nil {
		return ProtocolError("stdio write failed")
	}
	return nil
}
func (c *Client) request(method string, params any) error {
	return c.write(map[string]any{"jsonrpc": "2.0", "id": c.next, "method": method, "params": params})
}

// ProtocolError contains fixed local diagnostics, never adapter response text.
type ProtocolError string

func (e ProtocolError) Error() string { return string(e) }

const ErrFrameTooLarge ProtocolError = "adapter frame exceeded 32 MiB"

type RPCError int

func (e RPCError) Error() string { return fmt.Sprintf("RPC error %d", int(e)) }

func (c *Client) decode(f frame, result any) error {
	if string(f.ID) != strconv.Itoa(c.next) {
		return ProtocolError("unexpected response id")
	}
	if f.Error != nil {
		var detail struct{ Reason, SessionID string }
		_ = json.Unmarshal(f.Error.Data, &detail)
		switch {
		case f.Error.Code == -32002 && detail.SessionID != "", f.Error.Code == -32600 && detail.Reason == "archived":
			return ErrSessionUnavailable
		case f.Error.Code == -32600 && detail.Reason == "thread_active_writer":
			return ErrActiveWriter
		case f.Error.Code == -32602 && detail.Reason == "invalid_cursor":
			return ErrInvalidCursor
		}
		return RPCError(f.Error.Code)
	}
	if len(f.Result) == 0 || (f.Result[0] != '{' && string(f.Result) != "null") || json.Unmarshal(f.Result, result) != nil {
		return ProtocolError("invalid result")
	}
	return nil
}

func (c *Client) nextResponse(notify func(string, json.RawMessage)) (frame, error) {
	for c.reader.Scan() {
		var f frame
		if json.Unmarshal(c.reader.Bytes(), &f) != nil || f.Version != "2.0" {
			return frame{}, ProtocolError("invalid JSON-RPC frame")
		}
		if f.Method == "" {
			return f, nil
		}
		if len(f.ID) == 0 {
			if f.Method == "$/cancel_request" {
				if err := c.cancelPermission(f.Params); err != nil {
					return frame{}, err
				}
				continue
			}
			if notify != nil {
				notify(f.Method, f.Params)
			}
			continue
		}
		reply := map[string]any{"jsonrpc": "2.0", "id": f.ID}
		if f.Method == "session/request_permission" {
			if c.queuePermission(f) {
				continue
			}
			reply["result"] = map[string]any{"outcome": map[string]string{"outcome": "cancelled"}}
		} else {
			reply["error"] = map[string]any{"code": -32601, "message": "Client method not supported"}
		}
		if err := c.write(reply); err != nil {
			return frame{}, err
		}
	}
	if errors.Is(c.reader.Err(), bufio.ErrTooLong) {
		return frame{}, ErrFrameTooLarge
	}
	if c.reader.Err() != nil {
		return frame{}, ProtocolError("stdio read failed")
	}
	return frame{}, ProtocolError("agent closed stdout before response")
}
