package cxcore

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"

	"go.yaml.in/yaml/v3"
)

const (
	ProfilesFile      = "profiles.json"
	maxProfiles       = 256
	maxProfileYAML    = 4 << 20
	maxProfileRequest = 24 << 20
	maxProfilesFile   = 64 << 20
)

var (
	profileID           = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,128}$`)
	errRevision         = errors.New("服务器配置已更新，请刷新后重试")
	errInvalidProfiles  = errors.New("配置库格式错误")
	errProfilesTooLarge = errors.New("配置库或配置内容过大")
	errMissingRuntime   = errors.New("切换或修改当前配置需要运行时配置")
	errRestoreRuntime   = errors.New("配置未保存，旧配置恢复失败，请重启服务")
)

type webProfile struct {
	ID        string    `json:"id"`
	Name      string    `json:"name"`
	URL       *string   `json:"url"` // required, empty for a local file
	RawYAML   string    `json:"rawYaml"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// A URL edit is metadata only while the profile stays in the same trust class.
func (p webProfile) runtimeChanged(old webProfile) bool {
	return p.RawYAML != old.RawYAML || (*p.URL == "") != (*old.URL == "")
}

type profileCatalog struct {
	Revision string       `json:"revision"`
	ActiveID string       `json:"activeProfileId"`
	Profiles []webProfile `json:"profiles"`
}

type profileState struct {
	profileCatalog
	Runtime string `json:"runtime"`
}

type profileChange struct {
	Revision string      `json:"revision"`
	ActiveID *string     `json:"activeProfileId"`
	Profile  *webProfile `json:"profile"`
	DeleteID *string     `json:"deleteId"`
	Payload  *string     `json:"payload"`
}

// Lock order: coreMu, then mu. Readers copy the immutable catalog before writing
// a response. The explicit startup override is not the saved default runtime.
type WebProfiles struct {
	mu       sync.Mutex
	home     string
	validURL func(raw string, checkHost bool) bool
	state    profileState
	liveYAML string
	override *profileState
}

func (s *WebProfiles) validateProfile(p *webProfile, checkSubscription bool) error {
	if len(p.RawYAML) > maxProfileYAML || len(p.Name) > 512 {
		return errProfilesTooLarge
	}
	if !profileID.MatchString(p.ID) || strings.TrimSpace(p.Name) == "" || strings.IndexFunc(p.Name, unicode.IsControl) >= 0 ||
		p.URL == nil || (*p.URL != "" && !s.validURL(*p.URL, checkSubscription)) || p.UpdatedAt.IsZero() {
		return errInvalidProfiles
	}
	p.UpdatedAt = p.UpdatedAt.UTC()
	// The source is not the effective runtime. Check its shape without creating
	// proxy adapters, opening files or initializing providers for inactive items.
	var doc map[string]any
	dec := yaml.NewDecoder(strings.NewReader(p.RawYAML))
	if dec.Decode(&doc) != nil || len(doc) == 0 || dec.Decode(new(yaml.Node)) != io.EOF {
		return errInvalidProfiles
	}
	if checkSubscription && *p.URL != "" && !s.validSubscription(doc) {
		return errInvalidProfiles
	}
	return nil
}

func (c profileCatalog) find(id string) int {
	return slices.IndexFunc(c.Profiles, func(p webProfile) bool { return p.ID == id })
}

func (c profileCatalog) activeLocal() bool {
	i := c.find(c.ActiveID)
	return i >= 0 && *c.Profiles[i].URL == ""
}

func (s *WebProfiles) load(data []byte) error {
	var state profileState
	if decodeObject(data, &state) != nil || state.Revision == "0" || !profileID.MatchString(state.Revision) ||
		state.Profiles == nil || len(state.Profiles) > maxProfiles || len(state.Runtime) > maxControllerBody ||
		(state.ActiveID != "" && (state.Runtime == "" || state.find(state.ActiveID) < 0)) {
		return errInvalidProfiles
	}
	seen := make(map[string]bool)
	for i := range state.Profiles {
		p := &state.Profiles[i]
		if seen[p.ID] || s.validateProfile(p, false) != nil {
			return errInvalidProfiles
		}
		seen[p.ID] = true
	}
	s.state = state
	return nil
}

// OpenWebProfiles never resets or overwrites an unreadable store. An explicit
// --config takes precedence only for this session: invalidate previous clients'
// revisions, but don't rewrite the user's library on startup.
func OpenWebProfiles(home string, explicit bool, validURL func(raw string, checkHost bool) bool) (*WebProfiles, error) {
	s := &WebProfiles{home: home, validURL: validURL}
	s.state.Revision = "0"
	s.state.Profiles = []webProfile{}
	root, err := openExistingRoot(home)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	info, err := root.Lstat(ProfilesFile)
	if os.IsNotExist(err) {
		if explicit {
			s.beginOverride()
		}
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	data, err := readRegularFile(root, ProfilesFile, info, maxProfilesFile, false)
	if err != nil || s.load(data) != nil {
		return nil, errInvalidProfiles
	}
	if explicit {
		s.beginOverride()
	}
	return s, nil
}

func (s *WebProfiles) beginOverride() {
	saved := s.state
	s.override = &saved
	s.state.ActiveID = ""
	s.state.Runtime = ""
	s.state.Revision = rand.Text()
}

// HasRuntime is consulted before startup, before the store is shared.
func (s *WebProfiles) HasRuntime() bool { return s.state.Runtime != "" }

func (s *WebProfiles) Start(fallback []byte, addr, secret string) error {
	// Validate older saved subscriptions too. An empty selection on startup
	// may be the operator's own config.yaml with a mode/TUN patch.
	if s.state.ActiveID != "" && !s.state.activeLocal() {
		raw, err := decodeRuntime([]byte(s.state.Runtime))
		if err != nil || !s.validSubscriptionRuntime(raw) {
			return errInvalidProfiles
		}
	}
	return startWithStore(fallback, addr, secret, "", s)
}

func (s *WebProfiles) changed(req profileChange) (profileState, error) {
	if req.ActiveID == nil || (req.Profile != nil && req.DeleteID != nil) {
		return profileState{}, errInvalidProfiles
	}
	next := s.state
	next.Profiles = slices.Clone(next.Profiles)
	needsApply := *req.ActiveID != next.ActiveID
	if p := req.Profile; p != nil {
		i := next.find(p.ID)
		check := i < 0 || next.Profiles[i].RawYAML != p.RawYAML || p.URL != nil && *next.Profiles[i].URL != *p.URL
		if err := s.validateProfile(p, check); err != nil {
			return profileState{}, err
		}
		if i >= 0 {
			if p.ID == next.ActiveID && p.runtimeChanged(next.Profiles[i]) {
				needsApply = true
			}
			next.Profiles[i] = *p
		} else {
			if len(next.Profiles) >= maxProfiles {
				return profileState{}, errProfilesTooLarge
			}
			next.Profiles = slices.Insert(next.Profiles, 0, *p)
		}
	}
	if req.DeleteID != nil {
		i := next.find(*req.DeleteID)
		if i < 0 {
			return profileState{}, errInvalidProfiles
		}
		next.Profiles = slices.Delete(next.Profiles, i, i+1)
	}
	next.ActiveID = *req.ActiveID
	if next.ActiveID != "" && next.find(next.ActiveID) < 0 {
		return profileState{}, errInvalidProfiles
	}
	if req.Payload != nil {
		if len(*req.Payload) > maxControllerBody {
			return profileState{}, errProfilesTooLarge
		}
		if strings.TrimSpace(*req.Payload) == "" || (!needsApply && (req.DeleteID != nil || (req.Profile != nil && req.Profile.ID != next.ActiveID))) {
			return profileState{}, errInvalidProfiles
		}
		next.Runtime = *req.Payload
	} else if needsApply {
		return profileState{}, errMissingRuntime
	}
	next.Revision = rand.Text()
	return next, nil
}

func (s *WebProfiles) put(req profileChange) (int, string) {
	coreMu.Lock()
	defer coreMu.Unlock()
	if currentController == nil || currentController.web != s {
		return http.StatusServiceUnavailable, "内核尚未启动"
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if req.Revision == "" {
		return http.StatusBadRequest, "缺少配置版本"
	}
	if req.Revision != s.state.Revision {
		return http.StatusConflict, errRevision.Error()
	}
	next, err := s.changed(req)
	if err == nil {
		err = s.commit(next, req.Payload != nil)
	}
	switch {
	case err == nil:
		return http.StatusOK, next.Revision
	case errors.Is(err, errProfilesTooLarge):
		return http.StatusRequestEntityTooLarge, err.Error()
	case errors.Is(err, errInvalidProfiles), errors.Is(err, errListener):
		return http.StatusBadRequest, "配置无效或代理端口不可用，请检查配置和端口"
	case errors.Is(err, errMissingRuntime):
		return http.StatusBadRequest, err.Error()
	case errors.Is(err, errRestoreRuntime):
		return http.StatusInternalServerError, errRestoreRuntime.Error()
	default:
		return http.StatusInternalServerError, "配置库保存失败，请检查数据目录权限和空间"
	}
}

// ServeHTTP is mounted only behind the Web host's session and origin checks.
func (s *WebProfiles) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	respond := func(status int, value string) {
		key := "message"
		if status == http.StatusOK {
			key = "revision"
		}
		w.WriteHeader(status)
		_ = json.NewEncoder(w).Encode(map[string]string{key: value})
	}
	switch r.Method {
	case http.MethodGet:
		s.mu.Lock()
		catalog := s.state.profileCatalog
		s.mu.Unlock()
		if r.URL.Query().Get("revision") == catalog.Revision {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		_ = json.NewEncoder(w).Encode(catalog)
	case http.MethodPut:
		body, err := io.ReadAll(io.LimitReader(r.Body, maxProfileRequest+1))
		if len(body) > maxProfileRequest {
			respond(http.StatusRequestEntityTooLarge, "配置请求过大")
			return
		}
		var req profileChange
		if err != nil || decodeObject(body, &req) != nil {
			respond(http.StatusBadRequest, "请求格式错误")
			return
		}
		respond(s.put(req))
	default:
		w.Header().Set("Allow", "GET, PUT")
		respond(http.StatusMethodNotAllowed, "仅支持 GET 和 PUT 请求")
	}
}
