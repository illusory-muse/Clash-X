// Package profiles owns catalog invariants independently of the host and engine.
package profiles

import (
	"errors"
	"io"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"

	"go.yaml.in/yaml/v3"
)

const (
	MaxProfiles    = 256
	MaxProfileYAML = 4 << 20
)

var (
	idPattern         = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,128}$`)
	ErrRevision       = errors.New("服务器配置已更新，请刷新后重试")
	ErrInvalid        = errors.New("配置库格式错误")
	ErrTooLarge       = errors.New("配置库或配置内容过大")
	ErrMissingRuntime = errors.New("切换或修改当前配置需要运行时配置")
)

type Profile struct {
	ID        string    `json:"id"`
	Name      string    `json:"name"`
	URL       *string   `json:"url"` // required, empty for a local file
	RawYAML   string    `json:"rawYaml"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// A URL edit is metadata only while the profile stays in the same trust class.
func (p Profile) runtimeChanged(old Profile) bool {
	return p.RawYAML != old.RawYAML || (*p.URL == "") != (*old.URL == "")
}

type Catalog struct {
	Revision string    `json:"revision"`
	ActiveID string    `json:"activeProfileId"`
	Profiles []Profile `json:"profiles"`
}

type State struct {
	Catalog
	Runtime string `json:"runtime"`
}

type Change struct {
	Revision string   `json:"revision"`
	ActiveID *string  `json:"activeProfileId"`
	Profile  *Profile `json:"profile"`
	DeleteID *string  `json:"deleteId"`
	Payload  *string  `json:"payload"`
}

type Policy struct {
	ValidURL          func(string) bool
	ValidSubscription func(map[string]any) bool
	MaxRuntime        int
}

// ValidateStored checks the whole decoded document and normalizes timestamps
// before it becomes visible.
// Revision "0" is reserved for the in-memory state before the first write.
func (s Policy) ValidateStored(state *State) error {
	if state.Revision == "0" || !idPattern.MatchString(state.Revision) ||
		state.Profiles == nil || len(state.Profiles) > MaxProfiles || len(state.Runtime) > s.MaxRuntime ||
		(state.ActiveID != "" && (state.Runtime == "" || state.find(state.ActiveID) < 0)) {
		return ErrInvalid
	}
	seen := make(map[string]bool, len(state.Profiles))
	for i := range state.Profiles {
		p := &state.Profiles[i]
		if seen[p.ID] || s.validate(p) != nil {
			return ErrInvalid
		}
		seen[p.ID] = true
	}
	return nil
}

func (s Policy) validate(p *Profile) error {
	if len(p.RawYAML) > MaxProfileYAML || len(p.Name) > 512 {
		return ErrTooLarge
	}
	if !idPattern.MatchString(p.ID) || strings.TrimSpace(p.Name) == "" || strings.IndexFunc(p.Name, unicode.IsControl) >= 0 ||
		p.URL == nil || (*p.URL != "" && (s.ValidURL == nil || !s.ValidURL(*p.URL))) || p.UpdatedAt.IsZero() {
		return ErrInvalid
	}
	// The source is not the effective runtime. Check its shape without creating
	// proxy adapters, opening files or initializing providers for inactive items.
	var doc map[string]any
	dec := yaml.NewDecoder(strings.NewReader(p.RawYAML))
	if dec.Decode(&doc) != nil || len(doc) == 0 || dec.Decode(new(yaml.Node)) != io.EOF {
		return ErrInvalid
	}
	if *p.URL != "" && (s.ValidSubscription == nil || !s.ValidSubscription(doc)) {
		return ErrInvalid
	}
	p.UpdatedAt = p.UpdatedAt.UTC()
	return nil
}

func (c Catalog) find(id string) int {
	return slices.IndexFunc(c.Profiles, func(p Profile) bool { return p.ID == id })
}

func (c Catalog) ActiveLocal() bool {
	i := c.find(c.ActiveID)
	return i >= 0 && *c.Profiles[i].URL == ""
}

// Change derives a candidate under the host's write lock. Only the touched
// profile needs revalidation. The host may publish the result after activation.
func (s Policy) Change(current State, req Change, revision string) (State, error) {
	if req.Revision != current.Revision {
		return State{}, ErrRevision
	}
	if req.ActiveID == nil || (req.Profile != nil && req.DeleteID != nil) ||
		revision == current.Revision || revision == "0" || !idPattern.MatchString(revision) {
		return State{}, ErrInvalid
	}
	next := current
	next.Profiles = slices.Clone(next.Profiles)
	needsApply := *req.ActiveID != next.ActiveID
	if req.Profile != nil {
		p := *req.Profile
		i := next.find(p.ID)
		if err := s.validate(&p); err != nil {
			return State{}, err
		}
		// Own the URL as well as the slice so later request edits cannot
		// retroactively change a committed profile's trust class.
		url := *p.URL
		p.URL = &url
		if i >= 0 {
			if p.ID == next.ActiveID && p.runtimeChanged(next.Profiles[i]) {
				needsApply = true
			}
			next.Profiles[i] = p
		} else {
			if len(next.Profiles) >= MaxProfiles {
				return State{}, ErrTooLarge
			}
			next.Profiles = slices.Insert(next.Profiles, 0, p)
		}
	}
	if req.DeleteID != nil {
		i := next.find(*req.DeleteID)
		if i < 0 {
			return State{}, ErrInvalid
		}
		next.Profiles = slices.Delete(next.Profiles, i, i+1)
	}
	next.ActiveID = *req.ActiveID
	if next.ActiveID != "" && next.find(next.ActiveID) < 0 {
		return State{}, ErrInvalid
	}
	if req.Payload != nil {
		if len(*req.Payload) > s.MaxRuntime {
			return State{}, ErrTooLarge
		}
		if strings.TrimSpace(*req.Payload) == "" || (!needsApply && (req.DeleteID != nil || (req.Profile != nil && req.Profile.ID != next.ActiveID))) {
			return State{}, ErrInvalid
		}
		next.Runtime = *req.Payload
	} else if needsApply {
		return State{}, ErrMissingRuntime
	}
	next.Revision = revision
	return next, nil
}

// A temporary --config changes what is running, not which library profile
// the operator chose for the next normal boot. Only an explicit apply takes over.
func Persisted(override *State, next State, apply bool) (State, error) {
	if override == nil || apply {
		return next, nil
	}
	if override.ActiveID != "" {
		i := next.find(override.ActiveID)
		j := override.find(override.ActiveID)
		if i < 0 || j < 0 || next.Profiles[i].runtimeChanged(override.Profiles[j]) {
			return State{}, ErrMissingRuntime
		}
	}
	next.ActiveID = override.ActiveID
	next.Runtime = override.Runtime
	return next, nil
}
