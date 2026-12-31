package cxcore

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"
)

// Provider refresh (upstream /cx/v1/providers/refresh) on concord's
// Clash REST surface: PUT /providers/proxies/{name} and
// PUT /providers/rules/{name} make concord re-download and apply.

const (
	providerRefreshConcurrency = 4
	providerRefreshBatchTTL    = 100 * time.Second
)

var errRefreshBusy = errors.New("Provider 刷新尚未结束")

const (
	providerKindProxy = "proxy"
	providerKindRule  = "rule"
)

type providerRef struct {
	Kind string `json:"kind"`
	Name string `json:"name"`
}

type providerFailure struct {
	Kind   string `json:"kind"`
	Name   string `json:"name"`
	Reason string `json:"reason"`
}

type providerRefreshResponse struct {
	Updated []providerRef     `json:"updated"`
	Failed  []providerFailure `json:"failed"`
	Aborted []providerRef     `json:"aborted"`
}

func newProviderRefreshResponse() providerRefreshResponse {
	return providerRefreshResponse{
		Updated: []providerRef{},
		Failed:  []providerFailure{},
		Aborted: []providerRef{},
	}
}

type refreshTask struct {
	kind string
	name string
}

func (t refreshTask) ref() providerRef { return providerRef{Kind: t.kind, Name: t.name} }

// snapshotRefreshTasks lists HTTP providers from the active config.
// Called under coreMu.
func (c *controller) snapshotRefreshTasks() []refreshTask {
	var tasks []refreshTask
	for name, provider := range c.runtime.active.ProxyProvider {
		if providerType(provider) == "http" {
			tasks = append(tasks, refreshTask{providerKindProxy, name})
		}
	}
	for name, provider := range c.runtime.active.RuleProvider {
		if providerType(provider) == "http" {
			tasks = append(tasks, refreshTask{providerKindRule, name})
		}
	}
	sort.Slice(tasks, func(i, j int) bool {
		if tasks[i].kind != tasks[j].kind {
			return tasks[i].kind < tasks[j].kind
		}
		return tasks[i].name < tasks[j].name
	})
	return tasks
}

func providerType(provider map[string]any) string {
	for key, value := range provider {
		if strings.EqualFold(key, "type") {
			if s, ok := value.(string); ok {
				return strings.ToLower(s)
			}
		}
	}
	return ""
}

type providerRefreshBatch struct {
	key    string
	cancel context.CancelFunc
	done   chan struct{}
	result providerRefreshResponse
}

type providerRefreshManager struct {
	mu     sync.Mutex
	active *providerRefreshBatch
	last   *providerRefreshBatch
}

func refreshBatchKey(c *controller, tasks []refreshTask) string {
	var b strings.Builder
	b.WriteString(c.runtime.active.Mode)
	for _, task := range tasks {
		b.WriteByte(0)
		b.WriteString(task.kind)
		b.WriteByte(':')
		b.WriteString(task.name)
	}
	return b.String()
}

// refreshProviders runs or joins a batch. Concurrent callers with the
// same task set share one batch; a different set while one runs is busy.
func (c *controller) runRefreshBatch(ctx context.Context) (providerRefreshResponse, error) {
	coreMu.RLock()
	if currentController != c {
		coreMu.RUnlock()
		return newProviderRefreshResponse(), errRefreshBusy
	}
	tasks := c.snapshotRefreshTasks()
	key := refreshBatchKey(c, tasks)
	coreMu.RUnlock()

	m := &c.providerRefresh
	m.mu.Lock()
	if m.active != nil {
		batch := m.active
		m.mu.Unlock()
		if batch.key != key {
			return newProviderRefreshResponse(), errRefreshBusy
		}
		select {
		case <-batch.done:
			return batch.result, nil
		case <-ctx.Done():
			return newProviderRefreshResponse(), ctx.Err()
		}
	}
	batchCtx, cancel := context.WithTimeout(context.Background(), providerRefreshBatchTTL)
	batch := &providerRefreshBatch{key: key, cancel: cancel, done: make(chan struct{})}
	m.active = batch
	m.mu.Unlock()

	go func() {
		defer cancel()
		batch.result = c.runProviderRefresh(batchCtx, tasks)
		m.mu.Lock()
		if m.active == batch {
			m.active = nil
		}
		m.last = batch
		m.mu.Unlock()
		close(batch.done)
	}()

	select {
	case <-batch.done:
		return batch.result, nil
	case <-ctx.Done():
		return newProviderRefreshResponse(), ctx.Err()
	}
}

func (c *controller) runProviderRefresh(ctx context.Context, tasks []refreshTask) providerRefreshResponse {
	result := newProviderRefreshResponse()
	var mu sync.Mutex
	sem := make(chan struct{}, providerRefreshConcurrency)
	var wg sync.WaitGroup
	for _, task := range tasks {
		wg.Add(1)
		go func(task refreshTask) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-ctx.Done():
				mu.Lock()
				result.Aborted = append(result.Aborted, task.ref())
				mu.Unlock()
				return
			}
			collection := "proxies"
			if task.kind == providerKindRule {
				collection = "rules"
			}
			status, _, err := c.runtime.client.request(ctx, http.MethodPut,
				"/providers/"+collection+"/"+url.PathEscape(task.name), nil)
			mu.Lock()
			defer mu.Unlock()
			switch {
			case ctx.Err() != nil:
				result.Aborted = append(result.Aborted, task.ref())
			case err == nil && status >= 200 && status < 300:
				result.Updated = append(result.Updated, task.ref())
			default:
				result.Failed = append(result.Failed, providerFailure{
					Kind: task.kind, Name: task.name, Reason: "download",
				})
			}
		}(task)
	}
	wg.Wait()
	sortRefs(result.Updated)
	sortRefs(result.Aborted)
	sort.Slice(result.Failed, func(i, j int) bool {
		if result.Failed[i].Kind != result.Failed[j].Kind {
			return result.Failed[i].Kind < result.Failed[j].Kind
		}
		return result.Failed[i].Name < result.Failed[j].Name
	})
	return result
}

func sortRefs(refs []providerRef) {
	sort.Slice(refs, func(i, j int) bool {
		if refs[i].Kind != refs[j].Kind {
			return refs[i].Kind < refs[j].Kind
		}
		return refs[i].Name < refs[j].Name
	})
}

// interrupt cancels the running batch (configuration mutation/stop).
func (m *providerRefreshManager) interrupt() {
	m.mu.Lock()
	batch := m.active
	m.mu.Unlock()
	if batch != nil {
		batch.cancel()
	}
}

// cancelForStop interrupts the running batch and returns a channel
// closed when it drains, or nil when nothing was running.
func (m *providerRefreshManager) cancelForStop() <-chan struct{} {
	m.mu.Lock()
	batch := m.active
	m.mu.Unlock()
	if batch == nil {
		return nil
	}
	batch.cancel()
	return batch.done
}

func (c *controller) refreshProviders(w http.ResponseWriter, r *http.Request) {
	result, err := c.runRefreshBatch(r.Context())
	if errors.Is(err, errRefreshBusy) {
		writeJSONError(w, r, http.StatusConflict, err.Error())
		return
	}
	if err != nil {
		writeJSONError(w, r, http.StatusServiceUnavailable, "Provider 刷新已取消")
		return
	}
	writeJSON(w, result)
}
