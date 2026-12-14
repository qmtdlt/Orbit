// Package usage reads account quotas and OpenAI organization usage, and redeems selected Codex reset credits.
package usage

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os/exec"
	"slices"
	"time"

	"github.com/qmtdlt/Orbit/services/orbit-core/internal/background"
	"github.com/qmtdlt/Orbit/services/orbit-core/internal/codexapp"
)

type Window struct {
	Group              string   `json:"group"`
	Label              string   `json:"label"`
	RemainingPercent   *float64 `json:"remainingPercent,omitempty"`
	RemainingAmount    *int64   `json:"remainingAmount,omitempty"`
	WindowDurationMins *int     `json:"windowDurationMins,omitempty"`
	ResetsAt           *int64   `json:"resetsAt,omitempty"`
}
type Credit struct {
	Group     string  `json:"group"`
	Balance   *string `json:"balance,omitempty"`
	Unlimited bool    `json:"unlimited"`
}
type Reset struct {
	ID        string `json:"id,omitempty"`
	Status    string `json:"status,omitempty"`
	ResetType string `json:"resetType,omitempty"`
	Title     string `json:"title"`
	ExpiresAt *int64 `json:"expiresAt,omitempty"`
}
type Resets struct {
	AvailableCount int     `json:"availableCount"`
	Credits        []Reset `json:"credits,omitempty"`
	CanReset       bool    `json:"canReset"`
}

func (c Reset) Available(now int64) bool {
	return c.ID != "" && c.Status == "available" && c.ResetType == "codexRateLimits" &&
		(c.ExpiresAt == nil || *c.ExpiresAt > now)
}

type Report struct {
	API       *OpenAIReport `json:"api,omitempty"`
	Windows   []Window      `json:"windows,omitempty"`
	Plan      string        `json:"plan,omitempty"`
	Credits   []Credit      `json:"credits,omitempty"`
	Resets    *Resets       `json:"resets,omitempty"`
	UpdatedAt int64         `json:"updatedAt"`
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
			out := Window{
				Group: group, Label: windowName(w.WindowDurationMins),
				WindowDurationMins: w.WindowDurationMins, ResetsAt: w.ResetsAt,
			}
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

func Codex(ctx context.Context) (Report, error) {
	var limits codexLimits
	if err := codexapp.Call(ctx, "account/rateLimits/read", nil, &limits); err != nil {
		return Report{}, err
	}
	return limits.report(), nil
}

// Never omit creditId: letting Codex choose could spend a different credit.
func ConsumeCodexReset(ctx context.Context, creditID, key string) (string, error) {
	if creditID == "" || key == "" {
		return "", errors.New("missing reset credit or idempotency key")
	}
	var result struct{ Outcome string }
	params := map[string]string{"creditId": creditID, "idempotencyKey": key}
	if err := codexapp.Call(ctx, "account/rateLimitResetCredit/consume", params, &result); err != nil {
		return "", err
	}
	switch result.Outcome {
	case "reset", "alreadyRedeemed", "nothingToReset", "noCredit":
		return result.Outcome, nil
	default:
		return "", errors.New("unknown Codex reset outcome")
	}
}

func Antigravity(ctx context.Context, path string) (Report, error) {
	cmd := exec.CommandContext(ctx, path, "usage", "--json")
	background.Hide(cmd)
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
			w := Window{Group: g.Name, Label: b.Name}
			var minutes int
			switch b.Window {
			case "weekly":
				minutes = 7 * 24 * 60
			case "5h":
				minutes = 5 * 60
			}
			if minutes > 0 {
				w.WindowDurationMins = &minutes
				w.Label = windowName(&minutes)
			}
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
