package cxcore

import (
	"slices"

	"github.com/metacubex/mihomo/tunnel/statistic"
)

func closeConnections(match func(statistic.Tracker) bool) {
	statistic.DefaultManager.Range(func(c statistic.Tracker) bool {
		if match(c) {
			_ = c.Close()
		}
		return true
	})
}

func closeAllConnections() {
	closeConnections(func(statistic.Tracker) bool { return true })
}

func closeGroupConnections(group string) {
	closeConnections(func(c statistic.Tracker) bool {
		return slices.Contains(c.Info().Chain, group)
	})
}
