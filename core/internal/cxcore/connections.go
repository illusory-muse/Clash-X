package cxcore

import (
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"slices"
	"time"
)

// Connection closing goes through concord's Clash REST controller:
// DELETE /connections closes all, DELETE /connections/{id} one.
// Upstream v0.8.7 closes stale connections after profile/mode/group
// changes; the host keeps that behavior on the concord surface.
func (c *controller) closeAllConnections() {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, _, _ = c.runtime.client.request(ctx, http.MethodDelete, "/connections", nil)
}

func (c *controller) closeGroupConnections(group string) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	status, data, err := c.runtime.client.request(ctx, http.MethodGet, "/connections", nil)
	if err != nil || status != http.StatusOK {
		return
	}
	var snapshot struct {
		Connections []struct {
			ID     string   `json:"id"`
			Chains []string `json:"chains"`
		} `json:"connections"`
	}
	if json.Unmarshal(data, &snapshot) != nil {
		return
	}
	for _, conn := range snapshot.Connections {
		if slices.Contains(conn.Chains, group) {
			_, _, _ = c.runtime.client.request(ctx, http.MethodDelete,
				"/connections/"+url.PathEscape(conn.ID), nil)
		}
	}
}
