package cxcore

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"net/url"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

// Group delay probe jobs (upstream /cx/v1/probes), implemented on
// concord's Clash REST surface: the plan comes from GET /proxies and
// each leaf is probed with GET /proxies/{name}/delay.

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
	kind    string
	now     string
	members []probeMember
}

type probePlan struct {
	leaves     []string
	refs       []probeRef
	groups     []*plannedGroup
	groupIndex map[string]*plannedGroup
}

type engineProxy struct {
	Name         string   `json:"name"`
	Type         string   `json:"type"`
	Now          string   `json:"now"`
	All          []string `json:"all"`
	ProviderName string   `json:"provider-name"`
}

func probeTestable(p engineProxy) bool {
	switch p.Type {
	case "Reject", "RejectDrop", "Pass", "PassRule", "Compatible":
		return false
	}
	switch p.Name {
	case "REJECT", "REJECT-DROP", "PASS":
		return false
	}
	return true
}

// buildProbePlan mirrors the visible group-card result set while keeping
// all probing on leaf adapters.
func buildProbePlan(proxies map[string]engineProxy, groupName string) (*probePlan, error) {
	root, ok := proxies[groupName]
	if !ok {
		return nil, errProbeGroupNotFound
	}
	if !groupTypes[root.Type] {
		return nil, errProbeNotGroup
	}
	plan := &probePlan{groupIndex: map[string]*plannedGroup{}}
	leafIndex := map[string]int{}
	addLeaf := func(p engineProxy) int {
		if idx, ok := leafIndex[p.Name]; ok {
			return idx
		}
		idx := len(plan.leaves)
		leafIndex[p.Name] = idx
		plan.leaves = append(plan.leaves, p.Name)
		plan.refs = append(plan.refs, probeRef{
			Name: p.Name, Provider: p.ProviderName, Kind: "leaf",
		})
		return idx
	}

	var needGroup func(p engineProxy)
	needGroup = func(p engineProxy) {
		if _, ok := plan.groupIndex[p.Name]; ok {
			return
		}
		if !groupTypes[p.Type] {
			return
		}
		pg := &plannedGroup{name: p.Name, kind: p.Type, now: p.Now}
		plan.groupIndex[p.Name] = pg
		plan.groups = append(plan.groups, pg)
		members := make([]engineProxy, 0, len(p.All))
		for _, name := range p.All {
			if member, ok := proxies[name]; ok {
				members = append(members, member)
			}
		}
		visit := func(m engineProxy) {
			if groupTypes[m.Type] {
				needGroup(m)
			} else {
				addLeaf(m)
			}
		}
		if p.Type == "LoadBalance" {
			for _, m := range members {
				if probeTestable(m) {
					visit(m)
				}
			}
		} else {
			selected := -1
			for i, m := range members {
				if m.Name == pg.now {
					selected = i
					break
				}
			}
			if selected >= 0 && probeTestable(members[selected]) {
				visit(members[selected])
			} else {
				for _, m := range members {
					if probeTestable(m) {
						visit(m)
					}
				}
			}
		}
		for _, m := range members {
			pm := probeMember{name: m.Name, testable: probeTestable(m), leaf: -1}
			if groupTypes[m.Type] {
				pm.isGroup = true
				pm.groupName = m.Name
			} else if idx, ok := leafIndex[m.Name]; ok {
				pm.leaf = idx
			}
			pg.members = append(pg.members, pm)
		}
	}

	for _, name := range root.All {
		member, ok := proxies[name]
		if !ok || !probeTestable(member) {
			continue
		}
		if groupTypes[member.Type] {
			needGroup(member)
		} else {
			addLeaf(member)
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
	expected    string
}

func newProbeJob(c *controller, plan *probePlan, url string, timeoutMs int, expected string) *probeJob {
	ctx, cancel := context.WithCancel(context.Background())
	results := make([]probeLeafView, len(plan.leaves))
	for i, ref := range plan.refs {
		results[i] = probeLeafView{Ref: ref, Outcome: "pending"}
	}
	return &probeJob{
		c: c, ctx: ctx, cancel: cancel, state: "running", plan: plan,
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
	name := j.plan.leaves[idx]
	ctx, cancel := context.WithTimeout(j.ctx, j.timeout+5*time.Second)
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
	defer done()
	query := url.Values{
		"url":     {j.url},
		"timeout": {strconv.Itoa(int(j.timeout / time.Millisecond))},
	}
	if j.expected != "" {
		query.Set("expected", j.expected)
	}
	status, data, err := j.c.runtime.client.request(ctx, http.MethodGet,
		"/proxies/"+url.PathEscape(name)+"/delay?"+query.Encode(), nil)
	if j.ctx.Err() != nil {
		j.finishLeaf(idx, 0, "aborted")
		return
	}
	if err != nil || status != http.StatusOK {
		if ctx.Err() != nil || status == http.StatusGatewayTimeout {
			// Concord answers a probe that outlived its timeout with 504
			// before our own deadline fires.
			j.finishLeaf(idx, 0, "timeout")
		} else {
			j.finishLeaf(idx, 0, "failed")
		}
		return
	}
	var result struct {
		Delay int `json:"delay"`
	}
	if json.Unmarshal(data, &result) != nil || result.Delay == 0 {
		j.finishLeaf(idx, 0, "failed")
		return
	}
	j.finishLeaf(idx, result.Delay, "ok")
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
		if group.kind == "LoadBalance" {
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
		req.URL = "https://www.gstatic.com/generate_204"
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
	if !validExpected(req.Expected) {
		writeJSONError(w, r, http.StatusBadRequest, "Body invalid")
		return
	}
	coreMu.RLock()
	if currentController != c || r.Context().Err() != nil {
		coreMu.RUnlock()
		writeJSONError(w, r, http.StatusServiceUnavailable, "内核已停止或会话已更换")
		return
	}
	status, data, err := c.runtime.client.request(r.Context(), http.MethodGet, "/proxies", nil)
	coreMu.RUnlock()
	if err != nil || status != http.StatusOK {
		writeJSONError(w, r, http.StatusBadGateway, "内核未响应")
		return
	}
	var snapshot struct {
		Proxies map[string]engineProxy `json:"proxies"`
	}
	if json.Unmarshal(data, &snapshot) != nil {
		writeJSONError(w, r, http.StatusBadGateway, "内核响应格式不正确")
		return
	}
	plan, err := buildProbePlan(snapshot.Proxies, req.Group)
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
	job := newProbeJob(c, plan, req.URL, req.Timeout, req.Expected)
	c.probeJobs.add(job)
	go job.run()
	writeJSON(w, job.view())
}

func validExpected(expected string) bool {
	// Concord parses the range list; the host only rejects shapes that
	// cannot be one (empty parts, non-numeric bounds).
	for _, part := range splitComma(expected) {
		lo, hi, ranged := cutDash(part)
		if !validStatusCode(lo) || ranged && !validStatusCode(hi) {
			return false
		}
	}
	return expected != ""
}

func splitComma(s string) []string {
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == ',' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	return append(out, s[start:])
}

func cutDash(s string) (string, string, bool) {
	for i := 0; i < len(s); i++ {
		if s[i] == '-' {
			return s[:i], s[i+1:], true
		}
	}
	return s, "", false
}

func validStatusCode(s string) bool {
	n, err := strconv.Atoi(s)
	return err == nil && n >= 100 && n <= 599
}

func (c *controller) handleProbe(w http.ResponseWriter, r *http.Request, id string) {
	job := c.probeJobs.get(id)
	if job == nil {
		writeJSONError(w, r, http.StatusNotFound, "测速任务不存在")
		return
	}
	switch r.Method {
	case http.MethodGet:
		writeJSON(w, job.view())
	case http.MethodDelete:
		job.cancel()
		writeJSON(w, job.view())
	default:
		w.Header().Set("Allow", "GET, DELETE")
		writeJSONError(w, r, http.StatusMethodNotAllowed, "仅支持 GET 或 DELETE 请求")
	}
}
