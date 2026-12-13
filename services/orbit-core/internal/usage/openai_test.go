package usage

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

type reportTransport func(*http.Request) (*http.Response, error)

func (f reportTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestOpenAIMonthlyReport(t *testing.T) {
	// Local Feb 1 is still January in UTC.
	now := time.Date(1970, 2, 1, 2, 0, 0, 0, time.FixedZone("UTC+8", 8*3600))
	client := &http.Client{Transport: reportTransport(func(r *http.Request) (*http.Response, error) {
		q := r.URL.Query()
		if r.URL.Scheme != "https" || r.URL.Host != "api.openai.com" || r.Method != "GET" || r.Header.Get("Authorization") != "Bearer test-credential" || q.Get("start_time") != "0" || q.Get("end_time") != "2656800" {
			t.Error("wrong organization request")
		}
		var body string
		switch r.URL.Path {
		case "/v1/organization/costs":
			if q.Get("group_by") != "line_item" {
				t.Error("missing costs grouping")
			}
			switch q.Get("page") {
			case "":
				body = `{"data":[{"start_time":0,"end_time":86400,"results":[{"amount":{"value":"0.0000001","currency":"usd"}}]}],"has_more":true,"next_page":"cursor"}`
			case "cursor":
				body = `{"data":[{"start_time":86400,"end_time":172800,"results":[{"amount":{"value":0.0020627,"currency":"usd"}}]}]}`
			default:
				t.Error("unexpected page")
			}
		case "/v1/organization/usage/completions":
			if q.Get("group_by") != "model" {
				t.Error("missing model grouping")
			}
			body = `{"data":[
                {"start_time":0,"end_time":86400,"results":[{"model":"realtime","num_model_requests":1,"input_tokens":3,"output_tokens":2,"project_id":"private-project"}]},
                {"start_time":86400,"end_time":172800,"results":[{"model":"realtime","num_model_requests":2,"input_tokens":0}]}
            ]}`
		case "/v1/organization/usage/audio_transcriptions":
			body = `{"data":[{"start_time":2592000,"end_time":2678400,"results":[{"model":"transcribe","num_model_requests":2,"seconds":31}]}]}`
		case "/v1/organization/usage/audio_speeches":
			body = `{"data":[{"start_time":0,"end_time":86400,"results":[]}]}`
		default:
			t.Error("unexpected endpoint")
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	report := readOpenAI(context.Background(), client, "test-credential", now)
	sections := report.API.Sections
	if report.API.Start != 0 || report.UpdatedAt != now.Unix() || len(sections) != 4 || sections[0].USD != "0.0020628" || sections[0].Through != 172800 {
		t.Fatalf("wrong coverage or decimal total: %+v", sections)
	}
	models := sections[1].Models
	if len(models) != 1 || models[0].Requests != 3 || models[0].Input == nil || *models[0].Input != 3 || models[0].Output != nil {
		t.Fatalf("missing metrics must stay unknown: %+v", models)
	}
	if sections[2].Through != now.Unix() || len(sections[2].Models) != 1 || sections[2].Models[0].Seconds == nil || *sections[2].Models[0].Seconds != 31 {
		t.Fatalf("wrong audio breakdown: %+v", sections[2])
	}
	if sections[3].Error != "" || len(sections[3].Models) != 0 || sections[3].Through != 86400 {
		t.Fatal("empty report treated as error or invented usage")
	}
	data, err := json.Marshal(report)
	if err != nil || strings.Contains(string(data), "private-project") || strings.Contains(string(data), "test-credential") {
		t.Fatal("unsafe response")
	}
}

func TestOpenAISectionErrors(t *testing.T) {
	client := &http.Client{Transport: reportTransport(func(r *http.Request) (*http.Response, error) {
		code, body := 200, `{"data":[]}`
		switch r.URL.Path {
		case "/v1/organization/usage/completions":
			code, body = 403, "private-error"
		case "/v1/organization/usage/audio_transcriptions":
			body = `{"data":[],"has_more":true}`
		case "/v1/organization/usage/audio_speeches":
			body = `{"data":[{"start_time":0,"end_time":3600,"results":[{"model":"voice","num_model_requests":1,"characters":5}]}]}`
		}
		return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	sections := readOpenAI(context.Background(), client, "test-credential", time.Unix(3600, 0)).API.Sections
	if sections[0].USD != "" || sections[0].Error != "" || sections[1].Error == "" || strings.Contains(sections[1].Error, "private-error") || sections[2].Error == "" || len(sections[3].Models) != 1 {
		t.Fatalf("expected independent safe results: %+v", sections)
	}
}
