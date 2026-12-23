package cxcore

import (
	"context"
	"errors"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

// One Flutter latency batch has six workers. Allow two simultaneous batches
// without creating an unbounded queue of requests for obsolete configurations.
const maxDelayProbes = 12

const delayDrainTimeout = 250 * time.Millisecond

var errDelayBusy = errors.New("上次测速尚未结束，配置未更改，请稍后重试")

type delayProbes struct {
	mu      sync.Mutex
	active  [maxDelayProbes]context.CancelFunc
	count   int
	drained chan struct{}
}

// Admission runs under coreMu.RLock. Completion must never take coreMu:
// a writer may already hold it while draining the previous configuration.
func (p *delayProbes) begin(cancel context.CancelFunc) func() {
	p.mu.Lock()
	defer p.mu.Unlock()
	for i, active := range p.active {
		if active != nil {
			continue
		}
		p.active[i] = cancel
		if p.count == 0 {
			p.drained = make(chan struct{})
		}
		p.count++
		return func() {
			p.mu.Lock()
			p.active[i] = nil
			p.count--
			if p.count == 0 {
				close(p.drained)
			}
			p.mu.Unlock()
		}
	}
	return nil
}

// Hold coreMu exclusively to prevent new admissions. Even ParseRawConfig
// temporarily updates process-wide DNS and dialer settings used by URLTest.
func (p *delayProbes) interrupt() error {
	p.mu.Lock()
	if p.count == 0 {
		p.mu.Unlock()
		return nil
	}
	drained := p.drained
	for _, cancel := range p.active {
		if cancel != nil {
			cancel()
		}
	}
	p.mu.Unlock()
	select {
	case <-drained:
		return nil
	case <-time.After(delayDrainTimeout):
		// A non-cooperative outbound still owns its slot until URLTest returns.
		// The caller must leave the process-wide resolver and dialer intact.
		return errDelayBusy
	}
}

type delayTarget struct {
	provider, name string
	bulk           bool
}

// Split before decoding. Proxy and provider names may themselves contain '/'.
func matchDelayTarget(escaped string) (delayTarget, bool) {
	var provider, name string
	parts := strings.SplitN(strings.TrimSuffix(escaped, "/"), "/", 7)
	switch {
	case len(parts) == 4 && parts[1] == "group" && parts[3] == "delay",
		len(parts) == 5 && parts[1] == "providers" && parts[2] == "proxies" && parts[4] == "healthcheck":
		// Upstream fans these out outside the probe budget. The group
		// endpoint can also reset a pinned choice before parsing its query.
		return delayTarget{bulk: true}, true
	case len(parts) == 4 && parts[1] == "proxies" && parts[3] == "delay":
		name = parts[2]
	case len(parts) == 6 && parts[1] == "providers" && parts[2] == "proxies" && parts[5] == "healthcheck" && parts[3] != "":
		provider, name = parts[3], parts[4]
	default:
		return delayTarget{}, false
	}
	provider, err := url.PathUnescape(provider)
	name, nameErr := url.PathUnescape(name)
	return delayTarget{provider: provider, name: name}, err == nil && nameErr == nil && name != ""
}

func (t delayTarget) lookup() constant.Proxy {
	if t.provider == "" {
		return tunnel.Proxies()[t.name]
	}
	if provider := tunnel.Providers()[t.provider]; provider != nil {
		for _, proxy := range provider.Proxies() {
			if proxy.Name() == t.name {
				return proxy
			}
		}
	}
	return nil
}

// The pinned upstream handler uses context.Background for probes. Carry both
// client cancellation and the lifetime of the current engine configuration.
func (c *controller) probeDelay(w http.ResponseWriter, r *http.Request, target delayTarget) {
	if target.bulk {
		writeJSONError(w, r, http.StatusForbidden, "不支持整组测速，请按节点测速")
		return
	}
	q := r.URL.Query()
	ms, err := strconv.ParseInt(q.Get("timeout"), 10, 16)
	expected, rangeErr := utils.NewUnsignedRanges[uint16](q.Get("expected"))
	if err != nil || ms < 0 || rangeErr != nil {
		writeJSONError(w, r, http.StatusBadRequest, "Body invalid")
		return
	}
	coreMu.RLock()
	if currentController != c || r.Context().Err() != nil {
		coreMu.RUnlock()
		writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
		return
	}
	proxy := target.lookup()
	if proxy == nil {
		coreMu.RUnlock()
		writeJSONError(w, r, http.StatusNotFound, "Resource not found")
		return
	}
	// A group's URLTest could read its selector after releasing coreMu.
	// The UI already expands batches into individual leaf-node requests.
	if _, group := proxy.Adapter().(outboundgroup.ProxyGroup); group {
		coreMu.RUnlock()
		writeJSONError(w, r, http.StatusForbidden, "请直接对组内节点测速")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), time.Duration(ms)*time.Millisecond)
	defer cancel()
	done := c.probes.begin(cancel)
	coreMu.RUnlock()
	if done == nil {
		writeJSONError(w, r, http.StatusTooManyRequests, "并发测速请求过多")
		return
	}
	// The request can finish on cancellation even if an adapter ignores it.
	// Only the worker can release its slot. No more than maxDelayProbes
	// workers can outlive their requests, including across engine restarts.
	result := make(chan uint16, 1)
	go func() {
		var delay uint16
		defer func() {
			if recover() != nil {
				delay = 0
			}
			done()
			result <- delay
		}()
		if ctx.Err() == nil {
			if value, err := proxy.URLTest(ctx, q.Get("url"), expected); err == nil {
				delay = value
			}
		}
	}()
	var delay uint16
	select {
	case delay = <-result:
	case <-ctx.Done():
	}
	switch {
	case ctx.Err() != nil:
		writeJSONError(w, r, http.StatusGatewayTimeout, "Timeout")
	case delay == 0:
		writeJSONError(w, r, http.StatusServiceUnavailable, "An error occurred in the delay test")
	default:
		render.JSON(w, r, render.M{"delay": delay})
	}
}
