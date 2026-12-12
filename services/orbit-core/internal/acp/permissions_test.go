package acp

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"unicode/utf8"
)

// Exercise both protocol shapes. A request must survive a reconnecting reader,
// but never be answerable twice or with a choice from another request.
func TestPermissionDecisions(t *testing.T) {
	var output bytes.Buffer
	client := &Client{writer: json.NewEncoder(&output)}
	client.BindPermissionSession("session", func() {})
	client.EnablePermissionUI()
	request := func(id, params string) {
		t.Helper()
		if !client.queuePermission(frame{ID: json.RawMessage(id), Params: json.RawMessage(params)}) {
			t.Fatal("request was declined")
		}
	}
	request("12", `{"sessionId":"session","toolCall":{"title":"Edit file"},"options":[{"optionId":"deny","name":"Deny","kind":"reject_once"}]}`)
	request(`"other"`, `{"sessionId":"session","title":"Network access","subject":{"type":"command","command":"git fetch","cwd":"/repo"},"options":[{"optionId":"yes","name":"Allow","kind":"allow_once"}]}`)
	requests := client.PendingPermissions()
	if len(requests) != 2 || requests[1].Detail != "git fetch\n/repo" || requests[0].Title != "Edit file" {
		t.Fatal(requests)
	}
	if _, err := client.ClaimPermission(requests[0].ID, "yes"); !errors.Is(err, ErrPermissionExpired) {
		t.Fatal("accepted unknown option")
	}
	send, err := client.ClaimPermission(requests[0].ID, "deny")
	if err != nil {
		t.Fatal(err)
	}
	if err := send(); err != nil {
		t.Fatal(err)
	}
	if err := client.cancelPermission(json.RawMessage(`{"requestId":"other"}`)); err != nil {
		t.Fatal(err)
	}
	decoder := json.NewDecoder(&output)
	for i, want := range []string{"selected", "cancelled"} {
		var response struct {
			ID     json.RawMessage
			Result struct {
				Outcome struct{ Outcome, OptionID string }
			}
		}
		if err := decoder.Decode(&response); err != nil {
			t.Fatal(err)
		}
		choice := response.Result.Outcome
		if choice.Outcome != want || (i == 0 && (string(response.ID) != "12" || choice.OptionID != "deny")) || (i == 1 && string(response.ID) != `"other"`) {
			t.Fatal(response)
		}
	}
	if len(client.PendingPermissions()) != 0 {
		t.Fatal("answered requests remained visible")
	}
	if _, err := client.ClaimPermission(requests[1].ID, "yes"); !errors.Is(err, ErrPermissionExpired) {
		t.Fatal("accepted expired request")
	}
}

func TestPermissionTruncatesOversizedDetail(t *testing.T) {
	client := &Client{}
	client.BindPermissionSession("session", func() {})
	client.EnablePermissionUI()
	large, _ := json.Marshal(map[string]string{"content": strings.Repeat("中", 60000)})
	params, _ := json.Marshal(map[string]any{
		"sessionId": "session",
		"toolCall":  map[string]any{"title": "Edit large file", "rawInput": json.RawMessage(large)},
		"options":   []map[string]string{{"optionId": "allow", "name": "Allow", "kind": "allow_once"}},
	})
	if !client.queuePermission(frame{ID: json.RawMessage("9"), Params: params}) {
		t.Fatal("oversized permission detail was silently cancelled")
	}
	requests := client.PendingPermissions()
	if len(requests) != 1 || !utf8.ValidString(requests[0].Detail) || !strings.HasSuffix(requests[0].Detail, "…（内容过长已截断）") {
		t.Fatalf("unexpected truncated permission: %+v", requests)
	}
}

func TestDecodeAcceptsNullResult(t *testing.T) {
	c := &Client{next: 2}
	var empty struct{}
	if err := c.decode(frame{ID: json.RawMessage("2"), Result: json.RawMessage("null")}, &empty); err != nil {
		t.Fatalf("null result rejected: %v", err)
	}
}
