package usage

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math/big"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Only aggregate fields cross the pairing boundary. The organization API can
// also return names, email addresses, project IDs and key IDs.
type OpenAIReport struct {
	Start    int64        `json:"start"`
	Sections []APISection `json:"sections"`
}

type APISection struct {
	Kind    string     `json:"kind"`
	Through int64      `json:"through,omitempty"`
	USD     string     `json:"usd,omitempty"`
	Models  []APIModel `json:"models,omitempty"`
	Error   string     `json:"error,omitempty"`
}

type APIModel struct {
	Model      string   `json:"model"`
	Requests   int64    `json:"requests"`
	Input      *int64   `json:"input,omitempty"`
	Output     *int64   `json:"output,omitempty"`
	Seconds    *float64 `json:"seconds,omitempty"`
	Characters *int64   `json:"characters,omitempty"`
}

type apiResult struct {
	Model      string   `json:"model"`
	Requests   *int64   `json:"num_model_requests"`
	Input      *int64   `json:"input_tokens"`
	Output     *int64   `json:"output_tokens"`
	Seconds    *float64 `json:"seconds"`
	Characters *int64   `json:"characters"`
	Amount     struct {
		Currency string      `json:"currency"`
		Value    json.Number `json:"value"`
	} `json:"amount"`
}

type apiPage struct {
	Data []struct {
		Start   int64       `json:"start_time"`
		End     int64       `json:"end_time"`
		Results []apiResult `json:"results"`
	} `json:"data"`
	More bool   `json:"has_more"`
	Next string `json:"next_page"`
}

var apiClient = &http.Client{
	Timeout:       18 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

var errReport = errors.New("OpenAI 报表暂不可用，请稍后刷新。")

func OpenAI(ctx context.Context, key string) Report {
	return readOpenAI(ctx, apiClient, key, time.Now().UTC())
}

func readOpenAI(ctx context.Context, client *http.Client, key string, now time.Time) Report {
	now = now.UTC()
	start := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, time.UTC).Unix()
	end := now.Unix()
	api := &OpenAIReport{Start: start, Sections: []APISection{
		{Kind: "costs"}, {Kind: "completions"}, {Kind: "audio_transcriptions"}, {Kind: "audio_speeches"},
	}}
	// Billing can lag behind usage. Preserve independent coverage and errors.
	var wg sync.WaitGroup
	for i := range api.Sections {
		wg.Add(1)
		go func() {
			defer wg.Done()
			kind := api.Sections[i].Kind
			section, err := fetchSection(ctx, client, key, kind, start, end)
			if err != nil {
				api.Sections[i].Error = err.Error()
				return
			}
			api.Sections[i] = section
		}()
	}
	wg.Wait()
	return Report{API: api, UpdatedAt: end}
}

func fetchSection(ctx context.Context, client *http.Client, key, kind string, start, end int64) (APISection, error) {
	section := APISection{Kind: kind}
	path, group := "usage/"+kind, "model"
	if kind == "costs" {
		path, group = "costs", "line_item"
	}
	params := url.Values{"start_time": {strconv.FormatInt(start, 10)}, "end_time": {strconv.FormatInt(end, 10)}, "bucket_width": {"1d"}, "limit": {"31"}, "group_by": {group}}
	models := map[string]*APIModel{}
	var total big.Rat
	hasCosts := false
	for page := 0; ; page++ {
		if page >= 32 {
			return APISection{}, errReport
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://api.openai.com/v1/organization/"+path+"?"+params.Encode(), nil)
		if err != nil {
			return APISection{}, errReport
		}
		req.Header.Set("Authorization", "Bearer "+key)
		data, err := readAPIPage(client, req)
		if err != nil {
			return APISection{}, err
		}
		for _, bucket := range data.Data {
			if bucket.Start < start || bucket.Start >= end || bucket.End <= bucket.Start || bucket.Results == nil {
				return APISection{}, errReport
			}
			section.Through = max(section.Through, min(end, bucket.End))
			for _, row := range bucket.Results {
				if kind == "costs" {
					value, ok := new(big.Rat).SetString(row.Amount.Value.String())
					if !ok || !strings.EqualFold(row.Amount.Currency, "usd") {
						return APISection{}, errReport
					}
					total.Add(&total, value)
					hasCosts = true
					continue
				}
				if row.Requests == nil {
					return APISection{}, errReport
				}
				if row.Model == "" {
					row.Model = "未标明模型"
				}
				m := models[row.Model]
				if m == nil {
					m = &APIModel{Model: row.Model}
					models[row.Model] = m
				}
				addMetric(&m.Input, row.Input, m.Requests)
				addMetric(&m.Output, row.Output, m.Requests)
				addMetric(&m.Seconds, row.Seconds, m.Requests)
				addMetric(&m.Characters, row.Characters, m.Requests)
				m.Requests += *row.Requests
			}
		}
		if !data.More {
			break
		}
		if data.Next == "" || data.Next == params.Get("page") {
			return APISection{}, errReport
		}
		params.Set("page", data.Next)
	}
	if hasCosts {
		precision, _ := total.FloatPrec()
		section.USD = total.FloatString(precision)
	}
	for _, model := range models {
		section.Models = append(section.Models, *model)
	}
	slices.SortFunc(section.Models, func(a, b APIModel) int { return strings.Compare(a.Model, b.Model) })
	return section, nil
}

// Missing metrics remain unknown instead of reporting an incomplete subtotal.
func addMetric[T int64 | float64](total **T, value *T, prior int64) {
	if value == nil || (prior != 0 && *total == nil) {
		*total = nil
		return
	}
	if *total == nil {
		*total = new(T)
	}
	**total += *value
}

func readAPIPage(client *http.Client, req *http.Request) (apiPage, error) {
	var page apiPage
	resp, err := client.Do(req)
	if err != nil {
		return page, errors.New("电脑无法连接 OpenAI 用量服务。")
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case 200:
	case 401, 403:
		return page, errors.New("请检查管理员密钥是否有效，并确认已授予 Usage API Scope 读取权限。")
	case 429:
		return page, errors.New("查询过于频繁，请稍后刷新。")
	default:
		return page, errReport
	}
	if json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(&page) != nil || page.Data == nil {
		return page, errReport
	}
	return page, nil
}
