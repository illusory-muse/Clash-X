package cxcore

import (
	"context"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

// One Flutter latency batch has six workers. Allow two simultaneous batches
// without creating an unbounded queue of requests for obsolete configurations.
const maxDelayProbes = 12

type delayProbes struct {
	mu     sync.Mutex
	active [maxDelayProbes]context.CancelFunc
	wg     sync.WaitGroup
}

// Admission runs under coreMu.RLock. Completion must never take coreMu:
// a writer may already hold it while draining the previous configuration.
func (p *delayProbes) begin(ctx context.Context, timeout time.Duration) (context.Context, func()) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for i, active := range p.active {
		if active != nil {
			continue
		}
		ctx, cancel := context.WithTimeout(ctx, timeout)
		p.active[i] = cancel
		p.wg.Add(1)
		return ctx, func() {
			cancel()
			p.mu.Lock()
			p.active[i] = nil
			p.mu.Unlock()
			p.wg.Done()
		}
	}
	return nil, nil
}

// Hold coreMu exclusively to prevent new admissions. Even ParseRawConfig
// temporarily updates process-wide DNS and dialer settings used by URLTest.
func (p *delayProbes) interrupt() {
	p.mu.Lock()
	for _, cancel := range p.active {
		if cancel != nil {
			cancel()
		}
	}
	p.mu.Unlock()
	p.wg.Wait()
}

type delayTarget struct {
	provider, name string
}

// Split before decoding. Proxy and provider names may themselves contain '/'.
func matchDelayTarget(escaped string) (delayTarget, bool) {
	var provider, name string
	parts := strings.SplitN(escaped, "/", 7)
	switch {
	case len(parts) == 4 && parts[1] == "proxies" && parts[3] == "delay":
		name = parts[2]
	case len(parts) == 6 && parts[1] == "providers" && parts[2] == "proxies" && parts[5] == "healthcheck" && parts[3] != "":
		provider, name = parts[3], parts[4]
	default:
		return delayTarget{}, false
	}
	provider, err := url.PathUnescape(provider)
	name, nameErr := url.PathUnescape(name)
	return delayTarget{provider, name}, err == nil && nameErr == nil && name != ""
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
	q := r.URL.Query()
	ms, err := strconv.ParseInt(q.Get("timeout"), 10, 16)
	expected, rangeErr := utils.NewUnsignedRanges[uint16](q.Get("expected"))
	if err != nil || rangeErr != nil {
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
	ctx, done := c.probes.begin(r.Context(), time.Duration(ms)*time.Millisecond)
	coreMu.RUnlock()
	if done == nil {
		writeJSONError(w, r, http.StatusTooManyRequests, "并发测速请求过多")
		return
	}
	// Release the slot before touching the client's socket, even on failure.
	delay, err, canceled := func() (uint16, error, bool) {
		defer done()
		value, err := proxy.URLTest(ctx, q.Get("url"), expected)
		return value, err, ctx.Err() != nil
	}()
	switch {
	case canceled:
		writeJSONError(w, r, http.StatusGatewayTimeout, "Timeout")
	case err != nil || delay == 0:
		writeJSONError(w, r, http.StatusServiceUnavailable, "An error occurred in the delay test")
	default:
		render.JSON(w, r, render.M{"delay": delay})
	}
}
