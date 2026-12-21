package cxcore

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/hub/executor"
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

// WebProfiles belongs to one Web controller. The same mutex protects legacy
// PUT/PATCH, profile revision checks, runtime application and file publication.
// Published catalogs are immutable so a slow GET never holds the mutation lock.
type WebProfiles struct {
	mu       sync.Mutex
	home     string
	validURL func(string) bool
	state    profileState
	running  *config.Config
}

func decodeProfiles(data []byte, dest any) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if !utf8.Valid(data) || dec.Decode(dest) != nil || dec.Decode(new(any)) != io.EOF {
		return errInvalidProfiles
	}
	return nil
}

func (s *WebProfiles) validateProfile(p *webProfile) error {
	if len(p.RawYAML) > maxProfileYAML || len(p.Name) > 512 {
		return errProfilesTooLarge
	}
	if !profileID.MatchString(p.ID) || strings.TrimSpace(p.Name) == "" || strings.IndexFunc(p.Name, unicode.IsControl) >= 0 ||
		p.URL == nil || (*p.URL != "" && !s.validURL(*p.URL)) || p.UpdatedAt.IsZero() {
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
	return nil
}

func (c profileCatalog) find(id string) int {
	return slices.IndexFunc(c.Profiles, func(p webProfile) bool { return p.ID == id })
}

func (s *WebProfiles) load(data []byte) error {
	var state profileState
	if decodeProfiles(data, &state) != nil || state.Revision == "0" || !profileID.MatchString(state.Revision) ||
		state.Profiles == nil || len(state.Profiles) > maxProfiles || len(state.Runtime) > maxControllerBody ||
		(state.ActiveID != "" && (state.Runtime == "" || state.find(state.ActiveID) < 0)) {
		return errInvalidProfiles
	}
	seen := make(map[string]bool)
	for i := range state.Profiles {
		p := &state.Profiles[i]
		if seen[p.ID] || s.validateProfile(p) != nil {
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
func OpenWebProfiles(home string, explicit bool, validURL func(string) bool) (*WebProfiles, error) {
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
		return s, nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > maxProfilesFile {
		return nil, errInvalidProfiles
	}
	f, err := root.Open(ProfilesFile)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxProfilesFile+1))
	if err != nil || len(data) > maxProfilesFile || s.load(data) != nil {
		return nil, errInvalidProfiles
	}
	if explicit && s.state.Runtime != "" {
		s.state.ActiveID = ""
		s.state.Runtime = ""
		s.state.Revision = rand.Text()
	}
	return s, nil
}

// HasRuntime is consulted before startup, before the store is shared.
func (s *WebProfiles) HasRuntime() bool { return s.state.Runtime != "" }

func (s *WebProfiles) Start(fallback []byte, addr, secret, activePath string) error {
	return startWithStore(fallback, addr, secret, activePath, s)
}

func (s *WebProfiles) changed(req profileChange) (profileState, error) {
	if req.ActiveID == nil || (req.Profile != nil && req.DeleteID != nil) {
		return profileState{}, errInvalidProfiles
	}
	next := s.state
	next.Profiles = slices.Clone(next.Profiles)
	needsApply := *req.ActiveID != next.ActiveID
	if p := req.Profile; p != nil {
		if err := s.validateProfile(p); err != nil {
			return profileState{}, err
		}
		if i := next.find(p.ID); i >= 0 {
			if p.ID == next.ActiveID && p.RawYAML != next.Profiles[i].RawYAML {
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

// Mihomo may write provider caches on apply and later on a timer. Never let a
// supplied path become a second writer to the store or escape the data root.
func (s *WebProfiles) safeProviderPath(name string) bool {
	if name == "" {
		return true
	}
	if filepath.IsAbs(name) {
		if name != filepath.Clean(name) {
			return false // a symlink followed by .. need not resolve lexically
		}
		rel, err := filepath.Rel(s.home, name)
		if err != nil {
			return false
		}
		name = rel
	}
	name = filepath.Clean(name)
	if !filepath.IsLocal(name) || name == "." {
		return false
	}
	for name != "." {
		if strings.EqualFold(name, ProfilesFile) {
			return false
		}
		info, err := os.Lstat(filepath.Join(s.home, name))
		if (err == nil && info.Mode()&os.ModeSymlink != 0) || (err != nil && !os.IsNotExist(err)) {
			return false
		}
		name = filepath.Dir(name)
	}
	return true
}

func (s *WebProfiles) parseRuntime(payload string) (*config.Config, error) {
	var doc yaml.Node
	dec := yaml.NewDecoder(strings.NewReader(payload))
	if dec.Decode(&doc) != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode ||
		len(doc.Content[0].Content) == 0 || dec.Decode(new(yaml.Node)) != io.EOF {
		return nil, errInvalidProfiles
	}
	raw := config.DefaultRawConfig()
	// Mihomo exits the process on iptables errors. A Web reload must be recoverable.
	if doc.Decode(raw) != nil || raw.IPTables.Enable || raw.Tun.FileDescriptor != 0 {
		return nil, errInvalidProfiles
	}
	for _, providers := range []map[string]map[string]any{raw.ProxyProvider, raw.RuleProvider} {
		for _, provider := range providers {
			for k, v := range provider {
				if strings.EqualFold(k, "path") {
					if path, ok := v.(string); !ok || !s.safeProviderPath(path) {
						return nil, errInvalidProfiles
					}
				}
			}
		}
	}
	return config.ParseRawConfig(raw)
}

// Stage a complete, private snapshot before touching the live core. Only the
// final rename publishes it. On post-apply failure restore the whole old config,
// including live mode and listener changes made via PATCH since the last PUT.
func (s *WebProfiles) commit(next profileState, apply bool) error {
	data, err := json.Marshal(next)
	if err != nil {
		return errInvalidProfiles
	}
	if len(data) > maxProfilesFile {
		return errProfilesTooLarge
	}
	root, err := openExistingRoot(s.home)
	if err != nil {
		return err
	}
	defer root.Close()
	info, err := root.Lstat(ProfilesFile)
	if (err == nil && !info.Mode().IsRegular()) || (err != nil && !os.IsNotExist(err)) {
		return errors.New("配置库路径不可用")
	}
	tmp, f, err := openRootTemp(root, ".", 0o600)
	if err != nil {
		return err
	}
	defer root.Remove(tmp)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	var replacement *config.Config
	var current *config.General
	if apply {
		current = executor.GetGeneral()
		replacement, err = s.parseRuntime(next.Runtime)
		if err != nil || preflightReplacement(current, replacement.General) != nil {
			return errInvalidProfiles
		}
		executor.ApplyConfig(replacement, true)
		if checkListeners(replacement, false) != nil {
			err = errInvalidProfiles
		}
	}
	if err == nil {
		err = root.Rename(tmp, ProfilesFile)
	}
	if err != nil {
		if apply {
			s.running.General = current
			executor.ApplyConfig(s.running, true)
			updateExitProxyFromExecutor(s.running.Users, true)
			if checkListeners(s.running, false) != nil {
				return errRestoreRuntime
			}
		}
		return err
	}
	if apply {
		s.running = replacement
		updateExitProxyFromExecutor(replacement.Users, true)
	}
	s.state = next
	return nil
}

func (s *WebProfiles) put(req profileChange) (int, string) {
	coreMu.RLock()
	defer coreMu.RUnlock()
	if currentController == nil || currentController.web != s {
		return http.StatusServiceUnavailable, "内核尚未启动"
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if req.Revision == "" {
		return http.StatusBadRequest, "缺少配置版本"
	}
	if req.Revision != s.state.Revision {
		return http.StatusConflict, "服务器配置已更新，请刷新后重试"
	}
	next, err := s.changed(req)
	if err == nil {
		err = s.commit(next, req.Payload != nil)
	}
	switch err {
	case nil:
		return http.StatusOK, next.Revision
	case errProfilesTooLarge:
		return http.StatusRequestEntityTooLarge, err.Error()
	case errInvalidProfiles:
		return http.StatusBadRequest, "配置无效或代理端口不可用，请检查配置和端口"
	case errMissingRuntime:
		return http.StatusBadRequest, err.Error()
	case errRestoreRuntime:
		return http.StatusInternalServerError, err.Error()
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
		if err != nil || decodeProfiles(body, &req) != nil {
			respond(http.StatusBadRequest, "请求格式错误")
			return
		}
		respond(s.put(req))
	default:
		w.Header().Set("Allow", "GET, PUT")
		respond(http.StatusMethodNotAllowed, "仅支持 GET 和 PUT 请求")
	}
}
