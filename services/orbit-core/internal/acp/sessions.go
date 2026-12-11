package acp

import "errors"

// SessionInfo contains only listing metadata; transcripts are read separately.
type SessionInfo struct {
	ID      string `json:"sessionId"`
	Cwd     string `json:"cwd"`
	Title   string `json:"title"`
	Updated string `json:"updatedAt"`
}

func (c *Client) ListSessions(cwd string, visit func([]SessionInfo)) error {
	params := map[string]any{}
	if cwd != "" {
		params["cwd"] = cwd
	}
	seen := map[string]bool{}
	for {
		var page struct {
			Sessions []SessionInfo `json:"sessions"`
			Next     *string       `json:"nextCursor"`
		}
		if err := c.Call("session/list", params, &page, nil); err != nil {
			return err
		}
		if page.Sessions == nil {
			return errors.New("session/list missing sessions")
		}
		for _, s := range page.Sessions {
			if s.ID == "" {
				return errors.New("list entry missing sessionId")
			}
		}
		visit(page.Sessions)
		if page.Next == nil {
			return nil
		}
		if seen[*page.Next] {
			return errors.New("repeated pagination cursor")
		}
		seen[*page.Next] = true
		params["cursor"] = *page.Next
	}
}
