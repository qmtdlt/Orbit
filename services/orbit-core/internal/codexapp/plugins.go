package codexapp

import (
	"context"
	"errors"
	"strings"
)

type Plugin struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Title       string `json:"title"`
	Description string `json:"description,omitempty"`
}

func InstalledPlugins(ctx context.Context, cwd string) ([]Plugin, error) {
	params := map[string][]string{"cwds": {cwd}}
	var catalog struct {
		Marketplaces []struct {
			Name    string
			Plugins []struct {
				ID, Name, Availability string
				Installed, Enabled     bool
				Interface              struct{ DisplayName, ShortDescription string }
			}
		}
	}
	err := Read(ctx, "plugin/installed", params, &catalog)
	if errors.Is(err, errUnknownMethod) {
		err = Read(ctx, "plugin/list", map[string]any{"cwds": []string{cwd}, "forceRefetch": false}, &catalog)
	}
	if err != nil {
		return nil, err
	}
	if catalog.Marketplaces == nil {
		return nil, errors.New("Codex did not return a plugin catalog")
	}
	plugins := []Plugin{}
	seen := map[string]bool{}
	for _, market := range catalog.Marketplaces {
		for _, item := range market.Plugins {
			if !item.Installed || !item.Enabled || item.Availability == "DISABLED_BY_ADMIN" || item.Name == "" {
				continue
			}
			id := item.ID
			if id == "" {
				id = item.Name + "@" + market.Name
			}
			if seen[id] || strings.ContainsAny(id, " []()<>/#?\\\t\r\n") || strings.ContainsAny(item.Name, "[]()\\\r\n") {
				continue
			}
			title := item.Interface.DisplayName
			if title == "" {
				title = item.Name
			}
			seen[id] = true
			plugins = append(plugins, Plugin{ID: id, Name: item.Name, Title: title, Description: item.Interface.ShortDescription})
		}
	}
	return plugins, nil
}
