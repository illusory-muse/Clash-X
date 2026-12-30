package cxcore

import (
	"context"
	"errors"
	"io"
	"math"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

const (
	probeWorkerLimit = 6
	probeBodyLimit   = 64 << 10
)

var (
	errProbeGroupNotFound = errors.New("代理组不存在")
	errProbeNotGroup      = errors.New("目标不是代理组")
	errProbeNoTargets     = errors.New("当前分组没有可测速的节点")
)

type probeRequest struct {
	Group    string `json:"group"`
	URL      string `json:"url,omitempty"`
	Timeout  int    `json:"timeout,omitempty"`
	Expected string `json:"expected,omitempty"`
}

type probeRef struct {
	Name     string `json:"name"`
	Provider string `json:"provider,omitempty"`
	Kind     string `json:"kind"`
}

type probeLeafView struct {
	Ref     probeRef `json:"ref"`
	Delay   int      `json:"delay"`
	Outcome string   `json:"outcome"`
}

type probeGroupView struct {
	Name  string `json:"name"`
	Delay *int   `json:"delay"`
}

type probeJobView struct {
	ID     string           `json:"id"`
	State  string           `json:"state"`
	Leaves []probeLeafView  `json:"leaves"`
	Groups []probeGroupView `json:"groups"`
}

type probeMember struct {
	name      string
	testable  bool
	isGroup   bool
	groupName string
	leaf      int
}

type plannedGroup struct {
	name    string
	kind    C.AdapterType
	now     string
	members []probeMember
}

type probePlan struct {
	leaves     []C.Proxy
	refs       []probeRef
	groups     []*plannedGroup
	groupIndex map[string]*plannedGroup
}

func probeTestable(p C.Proxy) bool {
	switch p.Type() {
	case C.Reject, C.RejectDrop, C.Pass, C.PassRule, C.Compatible:
		return false
	}
	switch p.Name() {
	case "REJECT", "REJECT-DROP", "PASS":
		return false
	}
	return true
}

func probeGroupOf(p C.Proxy) (outboundgroup.ProxyGroup, bool) {
	group, ok := p.Adapter().(outboundgroup.ProxyGroup)
	return group, ok
}

// buildProbePlan mirrors the visible group-card result set while keeping all
// probing on leaf adapters. Caller holds coreMu.RLock.
func buildProbePlan(groupName string) (*probePlan, error) {
	proxy, ok := tunnel.Proxies()[groupName]
	if !ok {
		return nil, errProbeGroupNotFound
	}
	root, ok := probeGroupOf(proxy)
	if !ok {
		return nil, errProbeNotGroup
	}
	plan := &probePlan{groupIndex: map[string]*plannedGroup{}}
	leafIndex := map[C.Proxy]int{}
	addLeaf := func(p C.Proxy) int {
		if idx, ok := leafIndex[p]; ok {
			return idx
		}
		idx := len(plan.leaves)
		leafIndex[p] = idx
		plan.leaves = append(plan.leaves, p)
		plan.refs = append(plan.refs, probeRef{
			Name: p.Name(), Provider: p.Adapter().ProxyInfo().ProviderName, Kind: "leaf",
		})
		return idx
	}

	var needGroup func(p C.Proxy)
	needGroup = func(p C.Proxy) {
		name := p.Name()
		if _, ok := plan.groupIndex[name]; ok {
			return
		}
		group, ok := probeGroupOf(p)
		if !ok {
			return
		}
		pg := &plannedGroup{name: name, kind: p.Type(), now: group.Now()}
		plan.groupIndex[name] = pg
		plan.groups = append(plan.groups, pg)
		members := group.Proxies()
		if p.Type() == C.LoadBalance {
			for _, m := range members {
				if !probeTestable(m) {
					continue
				}
				if _, ok := probeGroupOf(m); ok {
					needGroup(m)
				} else {
					addLeaf(m)
				}
			}
		} else {
			selected := -1
			for i, m := range members {
				if m.Name() == pg.now {
					selected = i
					break
				}
			}
			if selected >= 0 && probeTestable(members[selected]) {
				m := members[selected]
				if _, ok := probeGroupOf(m); ok {
					needGroup(m)
				} else {
					addLeaf(m)
				}
			} else {
				for _, m := range members {
					if !probeTestable(m) {
						continue
					}
					if _, ok := probeGroupOf(m); ok {
						needGroup(m)
					} else {
						addLeaf(m)
					}
				}
			}
		}
		for _, m := range members {
			pm := probeMember{name: m.Name(), testable: probeTestable(m), leaf: -1}
			if _, ok := probeGroupOf(m); ok {
				pm.isGroup = true
				pm.groupName = m.Name()
			} else if idx, ok := leafIndex[m]; ok {
				pm.leaf = idx
			}
			pg.members = append(pg.members, pm)
		}
	}

	for _, m := range root.Proxies() {
		if !probeTestable(m) {
			continue
		}
		if _, ok := probeGroupOf(m); ok {
			needGroup(m)
		} else {
			addLeaf(m)
		}
	}
	if len(plan.leaves) == 0 {
		return nil, errProbeNoTargets
	}
	return plan, nil
}

type probeJob struct {
	mu          sync.Mutex
	id          string
	c           *controller
	ctx         context.Context
	cancel      context.CancelFunc
	state       string
	plan        *probePlan
	results     []probeLeafView
	groupDelays map[string]*int
	url         string
	timeout     time.Duration
	expected    utils.IntRanges[uint16]
}

func newProbeJob(c *controller, id string, plan *probePlan, url string, timeoutMs int,
	expected utils.IntRanges[uint16]) *probeJob {
	ctx, cancel := context.WithCancel(context.Background())
	results := make([]probeLeafView, len(plan.leaves))
	for i, ref := range plan.refs {
		results[i] = probeLeafView{Ref: ref, Outcome: "pending"}
	}
	return &probeJob{
		id: id, c: c, ctx: ctx, cancel: cancel, state: "running", plan: plan,
		results: results, groupDelays: map[string]*int{}, url: url,
		timeout: time.Duration(timeoutMs) * time.Millisecond, expected: expected,
	}
}

func (j *probeJob) run() {
	var next atomic.Int64
	workers := min(probeWorkerLimit, len(j.plan.leaves))
	var wg sync.WaitGroup
	for range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				if j.ctx.Err() != nil {
					return
				}
				idx := int(next.Add(1) - 1)
				if idx >= len(j.plan.leaves) {
					return
				}
				j.probeLeaf(idx)
			}
		}()
	}
	wg.Wait()
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.ctx.Err() != nil {
		j.state = "canceled"
		for i := range j.results {
			if j.results[i].Outcome == "pending" {
				j.results[i].Outcome = "aborted"
			}
		}
		return
	}
	j.computeGroupsLocked()
	j.state = "done"
}

func (j *probeJob) probeLeaf(idx int) {
	proxy := j.plan.leaves[idx]
	ctx, cancel := context.WithTimeout(j.ctx, j.timeout)
	defer cancel()
	coreMu.RLock()
	if currentController != j.c || ctx.Err() != nil {
		coreMu.RUnlock()
		j.finishLeaf(idx, 0, "aborted")
		return
	}
	done := j.c.probes.begin(cancel)
	coreMu.RUnlock()
	if done == nil {
		j.finishLeaf(idx, 0, "busy")
		return
	}
	result := make(chan struct {
		delay uint16
		err   error
	}, 1)
	go func() {
		var delay uint16
		var err error
		defer func() {
			if recover() != nil {
				delay, err = 0, errors.New("probe panic")
			}
			done()
			result <- struct {
				delay uint16
				err   error
			}{delay, err}
		}()
		if ctx.Err() == nil {
			delay, err = proxy.URLTest(ctx, j.url, j.expected)
		}
	}()
	select {
	case res := <-result:
		if ctx.Err() != nil {
			if j.ctx.Err() != nil {
				j.finishLeaf(idx, 0, "aborted")
			} else {
				j.finishLeaf(idx, 0, "timeout")
			}
			return
		}
		if res.err != nil || res.delay == 0 {
			j.finishLeaf(idx, 0, "failed")
			return
		}
		j.finishLeaf(idx, int(res.delay), "ok")
	case <-ctx.Done():
		if j.ctx.Err() != nil {
			j.finishLeaf(idx, 0, "aborted")
		} else {
			j.finishLeaf(idx, 0, "timeout")
		}
	}
}

func (j *probeJob) finishLeaf(idx, delay int, outcome string) {
	j.mu.Lock()
	j.results[idx].Delay = delay
	j.results[idx].Outcome = outcome
	j.mu.Unlock()
}

func (j *probeJob) computeGroupsLocked() {
	memo := map[string]*int{}
	stack := map[string]bool{}
	var leafDelay func(int) *int
	leafDelay = func(idx int) *int {
		if idx < 0 || idx >= len(j.results) {
			return nil
		}
		res := j.results[idx]
		switch res.Outcome {
		case "ok":
			v := res.Delay
			return &v
		case "timeout", "failed":
			v := 0
			return &v
		default:
			return nil
		}
	}
	var groupDelay func(string) *int
	groupDelay = func(name string) *int {
		if v, ok := memo[name]; ok {
			return v
		}
		group := j.plan.groupIndex[name]
		if group == nil || stack[name] {
			return nil
		}
		stack[name] = true
		defer delete(stack, name)
		delays := make([]int, 0, len(group.members))
		var selected *int
		for _, member := range group.members {
			if !member.testable {
				continue
			}
			var delay *int
			if member.isGroup {
				delay = groupDelay(member.groupName)
			} else {
				delay = leafDelay(member.leaf)
			}
			if delay != nil {
				delays = append(delays, *delay)
			}
			if member.name == group.now {
				selected = delay
			}
		}
		var result *int
		if group.kind == C.LoadBalance {
			sum, count := 0, 0
			for _, delay := range delays {
				if delay > 0 {
					sum += delay
					count++
				}
			}
			if count > 0 {
				v := int(math.Round(float64(sum) / float64(count)))
				result = &v
			} else if len(delays) > 0 {
				v := 0
				result = &v
			}
		} else if selected != nil {
			result = selected
		} else {
			best := -1
			failed := false
			for _, delay := range delays {
				if delay > 0 {
					if best < 0 || delay < best {
						best = delay
					}
				} else if delay == 0 {
					failed = true
				}
			}
			if best >= 0 {
				result = &best
			} else if failed {
				v := 0
				result = &v
			}
		}
		memo[name] = result
		return result
	}
	for _, group := range j.plan.groups {
		j.groupDelays[group.name] = groupDelay(group.name)
	}
}

func (j *probeJob) view() probeJobView {
	j.mu.Lock()
	defer j.mu.Unlock()
	leaves := make([]probeLeafView, len(j.results))
	copy(leaves, j.results)
	groups := make([]probeGroupView, 0, len(j.plan.groups))
	for _, group := range j.plan.groups {
		var delay *int
		if v, ok := j.groupDelays[group.name]; ok && v != nil {
			copied := *v
			delay = &copied
		}
		groups = append(groups, probeGroupView{Name: group.name, Delay: delay})
	}
	return probeJobView{ID: j.id, State: j.state, Leaves: leaves, Groups: groups}
}

type probeJobManager struct {
	mu   sync.Mutex
	seq  uint64
	jobs map[string]*probeJob
}

func (m *probeJobManager) add(job *probeJob) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.jobs == nil {
		m.jobs = map[string]*probeJob{}
	}
	m.seq++
	job.id = formatProbeJobID(m.seq)
	m.jobs[job.id] = job
}

func formatProbeJobID(seq uint64) string {
	return "p" + strconv.FormatUint(seq, 10)
}

func (m *probeJobManager) get(id string) *probeJob {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.jobs[id]
}

func (m *probeJobManager) cancelAll() {
	m.mu.Lock()
	jobs := make([]*probeJob, 0, len(m.jobs))
	for _, job := range m.jobs {
		jobs = append(jobs, job)
	}
	m.mu.Unlock()
	for _, job := range jobs {
		job.cancel()
	}
}

func (m *probeJobManager) clear() {
	m.mu.Lock()
	m.jobs = nil
	m.mu.Unlock()
}

func readProbeBody(w http.ResponseWriter, r *http.Request) ([]byte, bool) {
	if r.Body == nil {
		return nil, true
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, probeBodyLimit))
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			writeJSONError(w, r, http.StatusRequestEntityTooLarge, "请求过大")
		} else {
			writeJSONError(w, r, http.StatusBadRequest, "无法读取请求")
		}
		return nil, false
	}
	return body, true
}

func (c *controller) startProbe(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", http.MethodPost)
		writeJSONError(w, r, http.StatusMethodNotAllowed, "仅支持 POST 请求")
		return
	}
	body, ok := readProbeBody(w, r)
	if !ok {
		return
	}
	var req probeRequest
	if decodeObject(body, &req) != nil || req.Group == "" {
		writeJSONError(w, r, http.StatusBadRequest, "请求无效")
		return
	}
	if req.URL == "" {
		req.URL = C.DefaultTestURL
	}
	if req.Timeout == 0 {
		req.Timeout = 6000
	}
	if req.Timeout < 0 || req.Timeout > 65535 {
		writeJSONError(w, r, http.StatusBadRequest, "Body invalid")
		return
	}
	if req.Expected == "" {
		req.Expected = "204"
	}
	expected, err := utils.NewUnsignedRanges[uint16](req.Expected)
	if err != nil {
		writeJSONError(w, r, http.StatusBadRequest, "Body invalid")
		return
	}
	coreMu.RLock()
	if currentController != c || r.Context().Err() != nil {
		coreMu.RUnlock()
		writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
		return
	}
	plan, err := buildProbePlan(req.Group)
	coreMu.RUnlock()
	switch {
	case errors.Is(err, errProbeGroupNotFound):
		writeJSONError(w, r, http.StatusNotFound, err.Error())
		return
	case errors.Is(err, errProbeNotGroup), errors.Is(err, errProbeNoTargets):
		writeJSONError(w, r, http.StatusBadRequest, err.Error())
		return
	case err != nil:
		writeJSONError(w, r, http.StatusBadRequest, "无法生成测速计划")
		return
	}
	job := newProbeJob(c, "", plan, req.URL, req.Timeout, expected)
	c.probeJobs.add(job)
	go job.run()
	render.JSON(w, r, job.view())
}

func (c *controller) handleProbe(w http.ResponseWriter, r *http.Request, id string) {
	job := c.probeJobs.get(id)
	if job == nil {
		writeJSONError(w, r, http.StatusNotFound, "测速任务不存在")
		return
	}
	switch r.Method {
	case http.MethodGet:
		render.JSON(w, r, job.view())
	case http.MethodDelete:
		job.cancel()
		render.JSON(w, r, job.view())
	default:
		w.Header().Set("Allow", "GET, DELETE")
		writeJSONError(w, r, http.StatusMethodNotAllowed, "仅支持 GET 或 DELETE 请求")
	}
}
