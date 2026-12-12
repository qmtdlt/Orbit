// Package usage reads account quota from the provider CLI on the paired host.
package usage

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"slices"
	"time"
)

type Window struct {
	Group            string   `json:"group"`
	Label            string   `json:"label"`
	RemainingPercent *float64 `json:"remainingPercent,omitempty"`
	RemainingAmount  *int64   `json:"remainingAmount,omitempty"`
	ResetsAt         *int64   `json:"resetsAt,omitempty"`
}
type Credit struct {
	Group     string  `json:"group"`
	Balance   *string `json:"balance,omitempty"`
	Unlimited bool    `json:"unlimited"`
}
type Reset struct {
	Title     string `json:"title"`
	ExpiresAt *int64 `json:"expiresAt,omitempty"`
}
type Resets struct {
	AvailableCount int     `json:"availableCount"`
	Credits        []Reset `json:"credits,omitempty"`
}
type Report struct {
	Windows   []Window `json:"windows,omitempty"`
	Plan      string   `json:"plan,omitempty"`
	Credits   []Credit `json:"credits,omitempty"`
	Resets    *Resets  `json:"resets,omitempty"`
	UpdatedAt int64    `json:"updatedAt"`
}
type codexWindow struct {
	UsedPercent        *float64
	WindowDurationMins *int
	ResetsAt           *int64
}
type bucket struct {
	LimitID, LimitName, PlanType string
	Primary, Secondary           *codexWindow
	Credits                      *struct {
		Balance   *string
		Unlimited bool
	}
}
type codexLimits struct {
	RateLimits            *bucket
	RateLimitsByLimitID   map[string]*bucket
	RateLimitResetCredits *Resets
}

func windowName(minutes *int) string {
	if minutes == nil {
		return "使用限额"
	}
	switch {
	case *minutes == 10080:
		return "每周使用限额"
	case *minutes == 1440:
		return "每日使用限额"
	case *minutes > 0 && *minutes%60 == 0:
		return fmt.Sprintf("%d 小时使用限额", *minutes/60)
	default:
		return fmt.Sprintf("%d 分钟使用限额", *minutes)
	}
}

func (r codexLimits) report() Report {
	report := Report{UpdatedAt: time.Now().Unix(), Resets: r.RateLimitResetCredits}
	buckets := r.RateLimitsByLimitID
	if buckets == nil {
		buckets = make(map[string]*bucket)
	}
	if b := r.RateLimits; b != nil {
		id := b.LimitID
		if id == "" {
			id = "codex"
		}
		if buckets[id] == nil {
			buckets[id] = b
		}
		report.Plan = b.PlanType
	}
	for _, id := range slices.Sorted(maps.Keys(buckets)) {
		b := buckets[id]
		if b == nil {
			continue
		}
		group := b.LimitName
		if group == "" {
			group = id
		}
		if group == "codex" {
			group = "Codex"
		}
		if report.Plan == "" {
			report.Plan = b.PlanType
		}
		for _, w := range []*codexWindow{b.Primary, b.Secondary} {
			if w == nil {
				continue
			}
			out := Window{Group: group, Label: windowName(w.WindowDurationMins), ResetsAt: w.ResetsAt}
			if w.UsedPercent != nil {
				remaining := max(0, min(100, 100-*w.UsedPercent))
				out.RemainingPercent = &remaining
			}
			report.Windows = append(report.Windows, out)
		}
		if c := b.Credits; c != nil && (c.Unlimited || c.Balance != nil) {
			report.Credits = append(report.Credits, Credit{group, c.Balance, c.Unlimited})
		}
	}
	return report
}

// App Server uses newline-delimited JSON. Only an initialized, read-only
// account query is issued. No conversation or turn is opened.
func Codex(ctx context.Context) (Report, error) {
	path := os.Getenv("CODEX_PATH")
	if path == "" {
		path = "codex"
	}
	cmd := exec.CommandContext(ctx, path, "app-server")
	in, err := cmd.StdinPipe()
	if err != nil {
		return Report{}, err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return Report{}, err
	}
	if err = cmd.Start(); err != nil {
		return Report{}, err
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
	read := func(id int) (json.RawMessage, error) {
		for scanner.Scan() {
			var f struct {
				ID     *int
				Result json.RawMessage
				Error  json.RawMessage
			}
			if err := json.Unmarshal(scanner.Bytes(), &f); err != nil {
				return nil, err
			}
			if f.ID != nil && *f.ID == id {
				if len(f.Error) > 0 || len(f.Result) == 0 {
					return nil, errors.New("Codex account query unavailable")
				}
				return f.Result, nil
			}
		}
		return nil, errors.New("Codex connection ended")
	}
	if _, err = fmt.Fprintln(in, `{"method":"initialize","id":1,"params":{"clientInfo":{"name":"orbit","version":"1"},"capabilities":{"experimentalApi":true}}}`); err != nil {
		return Report{}, err
	}
	if _, err = read(1); err != nil {
		return Report{}, err
	}
	if _, err = fmt.Fprintln(in, `{"method":"initialized"}
{"method":"account/rateLimits/read","id":2}`); err != nil {
		return Report{}, err
	}
	raw, err := read(2)
	if err != nil {
		return Report{}, err
	}
	var limits codexLimits
	if err = json.Unmarshal(raw, &limits); err != nil {
		return Report{}, err
	}
	return limits.report(), nil
}

func Antigravity(ctx context.Context, path string) (Report, error) {
	cmd := exec.CommandContext(ctx, path, "usage", "--json")
	cmd.WaitDelay = 2 * time.Second
	data, err := cmd.Output()
	if err != nil {
		return Report{}, err
	}
	var response struct {
		Status  string
		Command struct {
			Name string
			Data struct {
				Groups []struct {
					Name    string
					Buckets []struct {
						Name, Window      string
						RemainingFraction *float64     `json:"remaining_fraction"`
						RemainingAmount   *json.Number `json:"remaining_amount"`
						ResetTime         string       `json:"reset_time"`
					}
				}
			}
		}
	}
	if err = json.Unmarshal(data, &response); err != nil {
		return Report{}, err
	}
	if response.Status != "SUCCESS" || response.Command.Name != "usage" || response.Command.Data.Groups == nil {
		return Report{}, errors.New("Antigravity quota unavailable")
	}
	report := Report{UpdatedAt: time.Now().Unix()}
	for _, g := range response.Command.Data.Groups {
		for _, b := range g.Buckets {
			label := b.Name
			switch b.Window {
			case "weekly":
				label = "每周使用限额"
			case "5h":
				label = "5 小时使用限额"
			}
			w := Window{Group: g.Name, Label: label}
			if b.RemainingAmount != nil {
				if amount, err := b.RemainingAmount.Int64(); err == nil {
					w.RemainingAmount = &amount
				}
			}
			if b.RemainingFraction != nil {
				percent := max(0, min(100, *b.RemainingFraction*100))
				w.RemainingPercent = &percent
			}
			if reset, err := time.Parse(time.RFC3339, b.ResetTime); err == nil {
				at := reset.Unix()
				w.ResetsAt = &at
			}
			report.Windows = append(report.Windows, w)
		}
	}
	return report, nil
}
