package cxcore

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"strings"
	"sync"

	"clashx/core/internal/application"
	"clashx/core/internal/profiles"
	"clashx/core/internal/storage"
)

const (
	ProfilesFile = "profiles.json"

	maxProfileRequest = 24 << 20
	maxProfilesFile   = 64 << 20
)

var (
	errRevision         = profiles.ErrRevision
	errInvalidProfiles  = profiles.ErrInvalid
	errProfilesTooLarge = profiles.ErrTooLarge
	errMissingRuntime   = profiles.ErrMissingRuntime
	errRestoreRuntime   = application.ErrRestore
)

type webProfile = profiles.Profile

// Lock order: coreMu, then mu. Readers copy the immutable catalog before writing
// a response. The explicit startup override is not the saved default runtime.
type WebProfiles struct {
	mu       sync.Mutex
	home     string
	validURL func(string) bool
	state    profiles.State
	liveYAML string
	override *profiles.State
}

func (s *WebProfiles) policy() profiles.Policy {
	return profiles.Policy{
		ValidURL:          s.validURL,
		ValidSubscription: s.subscriptionPolicy().ValidDocument,
		MaxRuntime:        maxControllerBody,
	}
}

func (s *WebProfiles) load(data []byte) error {
	var state profiles.State
	if decodeObject(data, &state) != nil || s.policy().ValidateStored(&state) != nil {
		return errInvalidProfiles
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
	root, err := storage.OpenExistingRoot(home)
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
	data, err := storage.ReadRegular(root, ProfilesFile, info, maxProfilesFile, false)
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

func (s *WebProfiles) revision() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state.Revision
}

func (s *WebProfiles) Start(fallback []byte, addr, secret string) error {
	return startRuntime(fallback, addr, secret, s)
}

func (s *WebProfiles) put(req profiles.Change) (int, string) {
	coreMu.Lock()
	defer coreMu.Unlock()
	if currentController == nil || currentController.web != s {
		return http.StatusServiceUnavailable, "内核尚未启动"
	}
	if currentController.runtime.uncertain {
		return http.StatusInternalServerError, errRestoreRuntime.Error()
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if req.Revision == "" {
		return http.StatusBadRequest, "缺少配置版本"
	}
	next, err := s.policy().Change(s.state, req, rand.Text())
	if err == nil {
		err = s.commit(next, req.Payload != nil)
	}
	switch {
	case err == nil:
		return http.StatusOK, next.Revision
	case errors.Is(err, errRevision), errors.Is(err, errDelayBusy), errors.Is(err, errRefreshBusy):
		return http.StatusConflict, err.Error()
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

// WebProfilesDiffPath is the read-only runtime comparison endpoint.
const WebProfilesDiffPath = "/api/cx/profiles/diff"

type diffRequest struct {
	Revision string  `json:"revision"`
	ActiveID string  `json:"activeProfileId"`
	Payload  *string `json:"payload"`
}

func writeProfileMessage(w http.ResponseWriter, status int, message string) {
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"message": message})
}

func readProfileRequest(r *http.Request, value any) (int, string) {
	body, err := io.ReadAll(io.LimitReader(r.Body, maxProfileRequest+1))
	if len(body) > maxProfileRequest {
		return http.StatusRequestEntityTooLarge, "配置请求过大"
	}
	if err != nil || decodeObject(body, value) != nil {
		return http.StatusBadRequest, "请求格式错误"
	}
	return 0, ""
}

func (s *WebProfiles) diff(req diffRequest) (bool, int, string) {
	if req.Revision == "" {
		return false, http.StatusBadRequest, "缺少配置版本"
	}
	if req.Payload == nil || strings.TrimSpace(*req.Payload) == "" {
		return false, http.StatusBadRequest, "缺少运行时配置"
	}
	if len(*req.Payload) > maxControllerBody {
		return false, http.StatusRequestEntityTooLarge, "运行时配置过大"
	}
	coreMu.RLock()
	if currentController == nil || currentController.web != s {
		coreMu.RUnlock()
		return false, http.StatusServiceUnavailable, "内核尚未启动"
	}
	uncertain := currentController.runtime.uncertain
	s.mu.Lock()
	revision := s.state.Revision
	activeID := s.state.ActiveID
	liveYAML := s.liveYAML
	s.mu.Unlock()
	coreMu.RUnlock()
	if req.Revision != revision {
		return false, http.StatusConflict, errRevision.Error()
	}
	return !uncertain && req.ActiveID == activeID && sameRuntimeYAML(*req.Payload, liveYAML), http.StatusOK, ""
}

func (s *WebProfiles) serveDiff(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", http.MethodPost)
		writeProfileMessage(w, http.StatusMethodNotAllowed, "仅支持 POST 请求")
		return
	}
	var req diffRequest
	if status, message := readProfileRequest(r, &req); status != 0 {
		writeProfileMessage(w, status, message)
		return
	}
	same, status, message := s.diff(req)
	if status != http.StatusOK {
		writeProfileMessage(w, status, message)
		return
	}
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(map[string]bool{"same": same})
}

// ServeHTTP is mounted only behind the Web host's session and origin checks.
func (s *WebProfiles) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if r.URL.Path == WebProfilesDiffPath {
		s.serveDiff(w, r)
		return
	}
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
		coreMu.RLock()
		uncertain := currentController != nil && currentController.web == s && currentController.runtime.uncertain
		s.mu.Lock()
		catalog := s.state.Catalog
		s.mu.Unlock()
		coreMu.RUnlock()
		if uncertain && r.URL.Query().Has("revision") {
			respond(http.StatusServiceUnavailable, errRestoreRuntime.Error())
			return
		}
		if r.URL.Query().Get("revision") == catalog.Revision {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		_ = json.NewEncoder(w).Encode(catalog)
	case http.MethodPut:
		var req profiles.Change
		if status, message := readProfileRequest(r, &req); status != 0 {
			respond(status, message)
			return
		}
		respond(s.put(req))
	default:
		w.Header().Set("Allow", "GET, PUT")
		respond(http.StatusMethodNotAllowed, "仅支持 GET 和 PUT 请求")
	}
}
