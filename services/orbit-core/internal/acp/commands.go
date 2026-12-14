package acp

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"
)

// Plan and side chats are negotiated via config options and fork capabilities.
// Never turn every advertisement (for instance /logout) into a menu action.
func MenuCommands(commands []Command) []string {
	menu := []string{}
	for _, c := range commands {
		if c.Type == "skill" || slices.Contains(menu, c.Name) {
			continue
		}
		switch c.Name {
		case "goal", "compact", "review", "status":
			menu = append(menu, c.Name)
		}
	}
	return menu
}

type Goal struct {
	Objective       string `json:"objective"`
	Status          string `json:"status"`
	TokensUsed      int64  `json:"tokensUsed"`
	TimeUsedSeconds int64  `json:"timeUsedSeconds"`
}

// A local /status result has no matching row in the Codex transcript.
type CommandStatus struct {
	MessageID string `json:"messageId"`
	Text      string `json:"text"`
}

// Called under the feed lock on the first echoed block of a new v2 turn.
func (l *liveFeed) markStatusPrompt(content json.RawMessage) {
	if len(content) == 0 || len(content) > 256 {
		return
	}
	var block struct{ Type, Text string }
	if content[0] == '[' {
		var blocks []struct{ Type, Text string }
		if json.Unmarshal(content, &blocks) != nil || len(blocks) != 1 {
			return
		}
		block = blocks[0]
	} else if json.Unmarshal(content, &block) != nil {
		return
	}
	if block.Type == "text" && strings.EqualFold(strings.TrimSpace(block.Text), "/status") {
		l.statusPending, l.commandStatus = true, nil
	}
}

func (l *liveFeed) setGoal(data json.RawMessage) {
	// An omitted key is an unrelated metadata patch. Explicit null clears.
	var g *Goal
	if len(data) == 0 || json.Unmarshal(data, &g) != nil || (g != nil && (g.Objective == "" || g.Status == "")) {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.goal == g || (g != nil && l.goal != nil && *g == *l.goal) {
		return
	}
	l.goal = g
	l.goalActivity = time.Now()
	l.signal()
}

// Allow automatic continuation across a short idle gap without marking
// the previous turn as running or holding abandoned leases indefinitely.
func (w *Writer) GoalContinuing() bool {
	l := &w.live
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.goal != nil && l.goal.Status == "active" && time.Since(l.goalActivity) < 30*time.Second
}

func (w *Writer) ControlGoal(action string) error {
	if !slices.Contains(w.client.GoalActions, action) {
		return errors.New("unsupported goal action")
	}
	if action == "resume" {
		// The extension waits for the entire resumed turn. Use the v2
		// insertion receipt so pause and steer remain usable during it.
		_, err := w.Prompt("/goal resume", "orbit-goal-"+rand.Text())
		return err
	}
	return w.call("_session/goal", map[string]string{"sessionId": w.session, "action": action}, &struct{}{})
}

func (l *liveFeed) setCompaction(status string) {
	switch status {
	case "in_progress", "completed", "failed", "cancelled":
		l.mu.Lock()
		defer l.mu.Unlock()
		l.compaction = status
		l.signal()
	}
}

func (l *V1Feed) Compaction(status string) { l.setCompaction(status) }
