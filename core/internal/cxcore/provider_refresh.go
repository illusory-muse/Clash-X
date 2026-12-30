package cxcore

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	adapterprovider "github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/common/utils"
	P "github.com/metacubex/mihomo/constant/provider"
	ruleprovider "github.com/metacubex/mihomo/rules/provider"
	"github.com/metacubex/mihomo/tunnel"
)

const (
	providerRefreshConcurrency = 4
	providerRefreshDownloadTTL = 20 * time.Second
	providerRefreshBatchTTL    = 100 * time.Second
	providerRefreshDrainTTL    = 250 * time.Millisecond
	providerRefreshLockRetry   = 10 * time.Millisecond
	providerRefreshLockTries   = 5
)

var errRefreshBusy = errors.New("上次提供者刷新尚未结束，配置未更改，请稍后重试")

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

type refreshProvider struct {
	kind        string
	name        string
	provider    P.Provider
	read        func(context.Context) ([]byte, error)
	apply       func([]byte) error
	unsupported bool
}

func (t refreshProvider) current() bool {
	switch t.kind {
	case providerKindProxy:
		current, ok := tunnel.Providers()[t.name]
		return ok && any(current) == any(t.provider)
	case providerKindRule:
		current, ok := tunnel.RuleProviders()[t.name]
		return ok && any(current) == any(t.provider)
	default:
		return false
	}
}

type refreshSnapshot struct {
	key   string
	tasks []refreshProvider
}

func buildRefreshProvider(kind, name string, p P.Provider) refreshProvider {
	task := refreshProvider{kind: kind, name: name, provider: p}
	switch v := p.(type) {
	case *adapterprovider.ProxySetProvider:
		task.read = func(ctx context.Context) ([]byte, error) {
			buf, _, err := v.Vehicle().Read(ctx, utils.HashType{})
			return buf, err
		}
		task.apply = func(buf []byte) error {
			_, _, err := v.SideUpdate(buf)
			return err
		}
	case *ruleprovider.RuleSetProvider:
		task.read = func(ctx context.Context) ([]byte, error) {
			buf, _, err := v.Vehicle().Read(ctx, utils.HashType{})
			return buf, err
		}
		task.apply = func(buf []byte) error {
			_, _, err := v.SideUpdate(buf)
			return err
		}
	default:
		task.unsupported = true
	}
	return task
}

// Called under coreMu.RLock. The key includes each provider instance so a
// configuration replacement cannot share a batch or its cached result.
func snapshotRefreshProvidersLocked() refreshSnapshot {
	tasks := make([]refreshProvider, 0, 8)
	for name, p := range tunnel.Providers() {
		if p.VehicleType() == P.HTTP {
			tasks = append(tasks, buildRefreshProvider(providerKindProxy, name, p))
		}
	}
	for name, p := range tunnel.RuleProviders() {
		if p.VehicleType() == P.HTTP {
			tasks = append(tasks, buildRefreshProvider(providerKindRule, name, p))
		}
	}
	sort.Slice(tasks, func(i, j int) bool {
		if tasks[i].kind != tasks[j].kind {
			return tasks[i].kind < tasks[j].kind
		}
		return tasks[i].name < tasks[j].name
	})
	var key strings.Builder
	for _, task := range tasks {
		fmt.Fprintf(&key, "%s\x00%s\x00%p;", task.kind, task.name, task.provider)
	}
	return refreshSnapshot{key: key.String(), tasks: tasks}
}

type refreshBatch struct {
	key    string
	ctx    context.Context
	cancel context.CancelFunc
	done   chan struct{}
	tasks  []refreshProvider
	result providerRefreshResponse
}

// Only the download phase is registered here. A mutation holding coreMu must
// not wait for a worker that is already trying to reacquire coreMu for apply.
type providerRefreshManager struct {
	mu               sync.Mutex
	batch            *refreshBatch
	downloads        int
	downloadsDrained chan struct{}
}

func (m *providerRefreshManager) beginDownload(ctx context.Context) func() {
	m.mu.Lock()
	if ctx.Err() != nil {
		m.mu.Unlock()
		return nil
	}
	if m.downloads == 0 {
		m.downloadsDrained = make(chan struct{})
	}
	m.downloads++
	m.mu.Unlock()
	var once sync.Once
	return func() {
		once.Do(func() {
			m.mu.Lock()
			m.downloads--
			if m.downloads == 0 {
				close(m.downloadsDrained)
			}
			m.mu.Unlock()
		})
	}
}

func (m *providerRefreshManager) interrupt() error {
	m.mu.Lock()
	if m.batch != nil {
		m.batch.cancel()
	}
	drained := m.downloadsDrained
	count := m.downloads
	m.mu.Unlock()
	if count == 0 {
		return nil
	}
	select {
	case <-drained:
		return nil
	case <-time.After(providerRefreshDrainTTL):
		return errRefreshBusy
	}
}

func (m *providerRefreshManager) cancelForStop() <-chan struct{} {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.batch != nil {
		m.batch.cancel()
	}
	if m.downloads == 0 {
		return nil
	}
	return m.downloadsDrained
}

func (c *controller) interruptDownloads() error {
	c.probeJobs.cancelAll()
	probeErr := c.probes.interrupt()
	refreshErr := c.providerRefresh.interrupt()
	if probeErr != nil {
		return probeErr
	}
	return refreshErr
}

func (c *controller) refreshProviders(w http.ResponseWriter, r *http.Request) {
	m := &c.providerRefresh
	for {
		coreMu.RLock()
		if currentController != c || r.Context().Err() != nil {
			coreMu.RUnlock()
			writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
			return
		}
		if c.runtime.uncertain {
			coreMu.RUnlock()
			writeJSONError(w, r, http.StatusInternalServerError, errRestoreRuntime.Error())
			return
		}
		snapshot := snapshotRefreshProvidersLocked()
		m.mu.Lock()
		if existing := m.batch; existing != nil {
			same := existing.key == snapshot.key && existing.ctx.Err() == nil
			done := existing.done
			m.mu.Unlock()
			coreMu.RUnlock()
			if same {
				select {
				case <-done:
					render.JSON(w, r, existing.result)
				case <-r.Context().Done():
				}
				return
			}
			sameKey := existing.key == snapshot.key
			select {
			case <-done:
				if sameKey {
					// The batch for this configuration was canceled (reload,
					// stop, or uncertainty). Never retarget the caller onto the
					// replacement configuration.
					render.JSON(w, r, existing.result)
					return
				}
				continue
			case <-r.Context().Done():
				return
			}
		}
		ctx, cancel := context.WithCancel(context.Background())
		batch := &refreshBatch{
			key: snapshot.key, ctx: ctx, cancel: cancel,
			done: make(chan struct{}), tasks: snapshot.tasks,
		}
		m.batch = batch
		m.mu.Unlock()
		coreMu.RUnlock()
		go c.runRefreshBatch(batch)
		select {
		case <-batch.done:
			render.JSON(w, r, batch.result)
		case <-r.Context().Done():
		}
		return
	}
}

func (c *controller) runRefreshBatch(batch *refreshBatch) {
	result := c.executeRefreshBatch(batch)
	batch.result = result
	batch.cancel()
	m := &c.providerRefresh
	m.mu.Lock()
	if m.batch == batch {
		m.batch = nil
	}
	m.mu.Unlock()
	close(batch.done)
}

type refreshTaskOutcome struct {
	done   bool
	status string
	reason string
}

func (c *controller) executeRefreshBatch(batch *refreshBatch) providerRefreshResponse {
	response := newProviderRefreshResponse()
	if len(batch.tasks) == 0 {
		return response
	}
	ctx, cancel := context.WithTimeout(batch.ctx, providerRefreshBatchTTL)
	defer cancel()
	outcomes := make([]refreshTaskOutcome, len(batch.tasks))
	jobs := make(chan int)
	workers := min(providerRefreshConcurrency, len(batch.tasks))
	var wg sync.WaitGroup
	for range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range jobs {
				outcomes[i] = c.refreshProviderTask(batch.ctx, ctx, batch.tasks[i])
				outcomes[i].done = true
			}
		}()
	}
	go func() {
		defer close(jobs)
		for i := range batch.tasks {
			select {
			case jobs <- i:
			case <-ctx.Done():
				return
			}
		}
	}()
	wg.Wait()
	for i, task := range batch.tasks {
		outcome := outcomes[i]
		if !outcome.done {
			if batch.ctx.Err() != nil {
				outcome = refreshTaskOutcome{done: true, status: "aborted"}
			} else {
				outcome = refreshTaskOutcome{done: true, status: "failed", reason: "download"}
			}
		}
		switch outcome.status {
		case "updated":
			response.Updated = append(response.Updated, providerRef{Kind: task.kind, Name: task.name})
		case "failed":
			response.Failed = append(response.Failed, providerFailure{Kind: task.kind, Name: task.name, Reason: outcome.reason})
		case "aborted":
			response.Aborted = append(response.Aborted, providerRef{Kind: task.kind, Name: task.name})
		}
	}
	sort.Slice(response.Updated, func(i, j int) bool {
		return providerRefLess(response.Updated[i], response.Updated[j])
	})
	sort.Slice(response.Failed, func(i, j int) bool {
		left, right := response.Failed[i], response.Failed[j]
		if left.Kind != right.Kind {
			return left.Kind < right.Kind
		}
		return left.Name < right.Name
	})
	sort.Slice(response.Aborted, func(i, j int) bool {
		return providerRefLess(response.Aborted[i], response.Aborted[j])
	})
	return response
}

func providerRefLess(left, right providerRef) bool {
	if left.Kind != right.Kind {
		return left.Kind < right.Kind
	}
	return left.Name < right.Name
}

func (c *controller) refreshProviderTask(parent, batchCtx context.Context, task refreshProvider) refreshTaskOutcome {
	if task.unsupported {
		return refreshTaskOutcome{done: true, status: "failed", reason: "unsupported"}
	}
	if parent.Err() != nil {
		return refreshTaskOutcome{done: true, status: "aborted"}
	}
	if batchCtx.Err() != nil {
		return refreshTaskOutcome{done: true, status: "failed", reason: "download"}
	}
	downloadCtx, cancel := context.WithTimeout(batchCtx, providerRefreshDownloadTTL)
	defer cancel()
	done := c.providerRefresh.beginDownload(downloadCtx)
	if done == nil {
		if parent.Err() != nil {
			return refreshTaskOutcome{done: true, status: "aborted"}
		}
		return refreshTaskOutcome{done: true, status: "failed", reason: "download"}
	}
	var (
		buf []byte
		err error
	)
	func() {
		defer done()
		buf, err = task.read(downloadCtx)
	}()
	if err != nil || buf == nil {
		if parent.Err() != nil {
			return refreshTaskOutcome{done: true, status: "aborted"}
		}
		return refreshTaskOutcome{done: true, status: "failed", reason: "download"}
	}
	return c.applyRefreshedProvider(parent, batchCtx, task, buf)
}

func (c *controller) applyRefreshedProvider(parent, batchCtx context.Context, task refreshProvider, buf []byte) refreshTaskOutcome {
	for range providerRefreshLockTries {
		if parent.Err() != nil {
			return refreshTaskOutcome{done: true, status: "aborted"}
		}
		if batchCtx.Err() != nil {
			return refreshTaskOutcome{done: true, status: "failed", reason: "download"}
		}
		if !coreMu.TryRLock() {
			timer := time.NewTimer(providerRefreshLockRetry)
			select {
			case <-timer.C:
			case <-parent.Done():
				timer.Stop()
			case <-batchCtx.Done():
				timer.Stop()
			}
			continue
		}
		if currentController != c || parent.Err() != nil || c.runtime.uncertain {
			coreMu.RUnlock()
			return refreshTaskOutcome{done: true, status: "aborted"}
		}
		if batchCtx.Err() != nil {
			coreMu.RUnlock()
			return refreshTaskOutcome{done: true, status: "failed", reason: "download"}
		}
		if !task.current() {
			coreMu.RUnlock()
			return refreshTaskOutcome{done: true, status: "aborted"}
		}
		err := task.apply(buf)
		coreMu.RUnlock()
		if err != nil {
			return refreshTaskOutcome{done: true, status: "failed", reason: providerApplyReason(err)}
		}
		return refreshTaskOutcome{done: true, status: "updated"}
	}
	if parent.Err() != nil {
		return refreshTaskOutcome{done: true, status: "aborted"}
	}
	if batchCtx.Err() != nil {
		return refreshTaskOutcome{done: true, status: "failed", reason: "download"}
	}
	return refreshTaskOutcome{done: true, status: "aborted"}
}

func providerApplyReason(err error) string {
	var pathErr *fs.PathError
	if errors.As(err, &pathErr) {
		return "write"
	}
	return "parse"
}
