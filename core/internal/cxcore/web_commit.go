package cxcore

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"reflect"

	"go.yaml.in/yaml/v3"

	"clashx/core/internal/profiles"
	"clashx/core/internal/storage"
)

func (s *WebProfiles) stage(next profiles.State, apply bool, activate func(func() error) error) error {
	durable, err := profiles.Persisted(s.override, next, apply)
	if err != nil {
		return err
	}
	if s.override != nil && !apply {
		// A stale tab must not mistake the default selection on the next
		// normal boot for the temporary runtime it just edited.
		durable.Revision = rand.Text()
	}
	data, err := json.Marshal(durable)
	if err != nil {
		return errInvalidProfiles
	}
	if len(data) > maxProfilesFile {
		return errProfilesTooLarge
	}
	root, err := storage.OpenExistingRoot(s.home)
	if err != nil {
		return errPublish
	}
	defer root.Close()
	staged, err := storage.Stage(root, ProfilesFile, bytes.NewReader(data), 0o600)
	if err != nil {
		return errPublish
	}
	defer staged.Discard()
	publish := staged.Publish
	if activate != nil {
		if err = activate(publish); err != nil {
			return err
		}
	} else if err = publish(); err != nil {
		return errPublish
	}
	if apply {
		s.liveYAML = next.Runtime
		s.override = nil
	}
	s.state = next
	return nil
}

// Runtime YAML may be re-encoded by a live patch; compare semantics so formatting
// alone never triggers an engine reload.
func runtimeValue(payload string) (any, bool) {
	doc, ok := singleRuntimeDocument([]byte(payload))
	if !ok {
		return nil, false
	}
	var value any
	if doc.Decode(&value) != nil {
		return nil, false
	}
	return value, true
}

func sameRuntimeYAML(a, b string) bool {
	if a == b {
		return true
	}
	left, ok := runtimeValue(a)
	if !ok {
		return false
	}
	right, ok := runtimeValue(b)
	if !ok {
		return false
	}
	return reflect.DeepEqual(left, right)
}

func activeRuntimeChanged(old, next profiles.State) bool {
	if old.ActiveID != next.ActiveID {
		return true
	}
	if old.ActiveID == "" {
		return false
	}
	find := func(state profiles.State) *profiles.Profile {
		for i := range state.Profiles {
			if state.Profiles[i].ID == state.ActiveID {
				return &state.Profiles[i]
			}
		}
		return nil
	}
	oldActive, nextActive := find(old), find(next)
	if oldActive == nil || nextActive == nil {
		return true
	}
	oldLocal := oldActive.URL == nil || *oldActive.URL == ""
	nextLocal := nextActive.URL == nil || *nextActive.URL == ""
	return oldActive.RawYAML != nextActive.RawYAML || oldLocal != nextLocal
}

func (s *WebProfiles) commit(next profiles.State, apply bool) error {
	if !apply {
		return s.stage(next, false, nil)
	}
	changed := s.override != nil || activeRuntimeChanged(s.state, next)
	if !changed && sameRuntimeYAML(next.Runtime, s.liveYAML) &&
		(currentController == nil || !currentController.runtime.uncertain) {
		// Reapplying the same source needs no engine reload or probe drain.
		return s.stage(next, true, func(publish func() error) error {
			return publish()
		})
	}
	return s.stage(next, true, func(publish func() error) error {
		cfg, err := parseRuntime([]byte(next.Runtime), s.home)
		if err != nil {
			return errInvalidProfiles
		}
		if currentController.runtime.active != nil {
			// mixed-port and TUN enable are taken over by Clash-X;
			// keep the live listener and tunnel state.
			cfg.MixedPort = currentController.runtime.active.MixedPort
			cfg.Tun.Enable = currentController.runtime.active.Tun.Enable
			// allow-lan is forced off by Clash-X (upstream v0.8.7);
			// a payload asking for LAN access is ignored, not applied.
			cfg.AllowLan = false
			cfg.BindAddress = ""
			// Controller/UI/secret fields are host-owned; a payload
			// carrying them is ignored (upstream sanitize), and
			// enginePayload rewrites the document concord runs.
			cfg.ExternalController = ""
			cfg.ExternalControllerTLS = ""
			cfg.ExternalControllerUnix = ""
			cfg.ExternalControllerPipe = ""
			cfg.ExternalControllerRoutingMark = 0
			cfg.ExternalDohServer = ""
			cfg.Secret = ""
			cfg.ExternalUI = ""
			cfg.ExternalUIName = ""
			cfg.ExternalUIURL = ""
			cfg.CorsPresent = false
			cfg.TLSPresent = false
		}
		// Empty selection is also used when deleting the last profile. Neither
		// that fallback nor a subscription can request new host privileges.
		if !next.ActiveLocal() && !s.validSubscriptionRuntime(cfg) {
			return errInvalidProfiles
		}
		if err := currentController.interruptDownloads(); err != nil {
			return err
		}
		if err := currentController.runtime.replace(cfg, publish); err != nil {
			return err
		}
		if changed {
			currentController.closeAllConnections()
		}
		return nil
	})
}

// Mode and TUN share the catalog revision. A delayed tab cannot overwrite
// a newer selection, and a simple toggle does not rebuild proxy providers.
func (s *WebProfiles) patch(p RuntimePatch, match string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if p.movesListener() {
		return "", errInvalidProfiles
	}
	if match != `"`+s.state.Revision+`"` {
		return "", errRevision
	}
	next := s.state
	next.Revision = rand.Text()
	state := &currentController.runtime
	previousMode := currentController.runtime.active.Mode
	if s.override != nil {
		if err := state.patch(p, nil); err != nil {
			return "", err
		}
		if p.Mode != nil && previousMode != *p.Mode {
			currentController.closeAllConnections()
		}
		s.state.Revision = next.Revision
		return next.Revision, nil
	}
	raw, err := patchRuntimeYAML(s.liveYAML, p)
	if err != nil {
		return "", err
	}
	next.Runtime = raw
	err = s.stage(next, true, func(publish func() error) error { return state.patch(p, publish) })
	if err != nil {
		return "", err
	}
	if p.Mode != nil && previousMode != *p.Mode {
		currentController.closeAllConnections()
	}
	return next.Revision, nil
}

func patchRuntimeYAML(source string, p RuntimePatch) (string, error) {
	var doc yaml.Node
	if err := yaml.Unmarshal([]byte(source), &doc); err != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return "", errInvalidProfiles
	}
	root := doc.Content[0]
	if p.Mode != nil {
		setYAMLField(&doc, root, "mode", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: *p.Mode})
	}
	if p.Tun != nil {
		tun := yamlField(root, "tun")
		if tun == nil || tun.Kind == yaml.AliasNode || tun.Tag == "!!null" {
			// A top-level merge or alias may supply the entire TUN block.
			// Materialize only this mapping, without editing its shared anchor.
			var inherited struct {
				Tun map[string]any `yaml:"tun"`
			}
			tun = &yaml.Node{}
			if root.Decode(&inherited) != nil || tun.Encode(inherited.Tun) != nil {
				return "", errInvalidProfiles
			}
			setYAMLField(&doc, root, "tun", tun)
		}
		if tun.Kind != yaml.MappingNode {
			return "", errInvalidProfiles
		}
		if tun.Anchor != "" {
			// Other aliases still need the original mapping, including its
			// nested anchors. Override only this use of it.
			original := *tun
			*tun = yaml.Node{Kind: yaml.MappingNode, Content: []*yaml.Node{
				{Kind: yaml.ScalarNode, Tag: "!!merge", Value: "<<"}, &original,
			}}
		}
		setYAMLField(&doc, tun, "enable", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: fmt.Sprint(*p.Tun.Enable)})
	}
	raw, err := yaml.Marshal(&doc)
	if err != nil || len(raw) > maxControllerBody {
		return "", errInvalidProfiles
	}
	// A live patch bypasses full engine parsing. Validate the serialized
	// document before it can become the next boot's only runtime.
	actual, err := decodeRuntime(raw)
	if err != nil || (p.Mode != nil && actual.Mode != *p.Mode) || (p.Tun != nil && actual.Tun.Enable != *p.Tun.Enable) {
		return "", errInvalidProfiles
	}
	return string(raw), nil
}

func yamlField(root *yaml.Node, key string) *yaml.Node {
	for i := 0; i < len(root.Content); i += 2 {
		if root.Content[i].Value == key {
			return root.Content[i+1]
		}
	}
	return nil
}

func setYAMLField(doc, root *yaml.Node, key string, value *yaml.Node) {
	for i := 0; i < len(root.Content); i += 2 {
		if root.Content[i].Value == key {
			if old := root.Content[i+1]; old.Anchor != "" {
				moveAnchorToFirstUse(doc, old)
			}
			root.Content[i+1] = value
			return
		}
	}
	root.Content = append(root.Content, &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: key}, value)
}

// Removing an anchored scalar would leave dangling aliases. Make the first
// reference define the old value so all later aliases keep resolving to it.
func moveAnchorToFirstUse(node, old *yaml.Node) bool {
	for i, child := range node.Content {
		if child.Kind == yaml.AliasNode && child.Alias == old {
			node.Content[i] = old
			return true
		}
		if moveAnchorToFirstUse(child, old) {
			return true
		}
	}
	return false
}
