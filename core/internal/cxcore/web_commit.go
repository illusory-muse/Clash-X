package cxcore

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"os"

	"github.com/metacubex/mihomo/listener"
	"go.yaml.in/yaml/v3"
)

// A temporary --config changes what is running, not which library profile
// the operator chose for the next normal boot. Only an explicit apply takes over.
func (s *WebProfiles) persisted(next profileState, apply bool) (profileState, error) {
	if s.override == nil || apply {
		return next, nil
	}
	old := s.override
	if old.ActiveID != "" {
		i := next.find(old.ActiveID)
		previous := old.Profiles[old.find(old.ActiveID)]
		if i < 0 || next.Profiles[i].runtimeChanged(previous) {
			return profileState{}, errMissingRuntime
		}
	}
	next.ActiveID = old.ActiveID
	next.Runtime = old.Runtime
	return next, nil
}

func (s *WebProfiles) stage(next profileState, apply bool, activate func(func() error) error) error {
	durable, err := s.persisted(next, apply)
	if err != nil {
		return err
	}
	data, err := json.Marshal(durable)
	if err != nil {
		return errInvalidProfiles
	}
	if len(data) > maxProfilesFile {
		return errProfilesTooLarge
	}
	root, err := openExistingRoot(s.home)
	if err != nil {
		return errPublish
	}
	defer root.Close()
	info, err := root.Lstat(ProfilesFile)
	if (err == nil && !info.Mode().IsRegular()) || (err != nil && !os.IsNotExist(err)) {
		return errPublish
	}
	tmp, f, err := openRootTemp(root, ".", 0o600)
	if err != nil {
		return errPublish
	}
	defer root.Remove(tmp)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return errPublish
	}
	publish := func() error { return root.Rename(tmp, ProfilesFile) }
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

func (s *WebProfiles) commit(next profileState, apply bool) error {
	if !apply {
		return s.stage(next, false, nil)
	}
	return s.stage(next, true, func(publish func() error) error {
		raw, err := decodeRuntime([]byte(next.Runtime))
		if err != nil {
			return errInvalidProfiles
		}
		// Empty selection is also used when deleting the last profile. Neither
		// that fallback nor a subscription can request new host privileges.
		if !next.activeLocal() && (!s.validSubscriptionRuntime(raw) || raw.Tun.Enable != listener.GetTunConf().Enable) {
			return errInvalidProfiles
		}
		cfg, err := parseDecodedRuntime(raw)
		if err != nil {
			return errInvalidProfiles
		}
		return currentController.runtime.replace(cfg, publish)
	})
}

// Mode and TUN share the catalog revision. A delayed tab cannot overwrite
// a newer selection, and a simple toggle does not rebuild proxy providers.
func (s *WebProfiles) patch(p runtimePatch, match string) (string, error) {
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
	if s.override != nil {
		if err := state.patch(p, nil); err != nil {
			return "", err
		}
		s.state.Revision = next.Revision
		return next.Revision, nil
	}
	var doc yaml.Node
	if err := yaml.Unmarshal([]byte(s.liveYAML), &doc); err != nil || len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return "", errInvalidProfiles
	}
	root := doc.Content[0]
	if p.Mode != nil {
		setYAMLField(root, "mode", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: p.Mode.String()})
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
			setYAMLField(root, "tun", tun)
		}
		if tun.Kind != yaml.MappingNode {
			return "", errInvalidProfiles
		}
		setYAMLField(tun, "enable", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: fmt.Sprint(*p.Tun.Enable)})
	}
	raw, err := yaml.Marshal(&doc)
	if err != nil || len(raw) > maxControllerBody {
		return "", errInvalidProfiles
	}
	next.Runtime = string(raw)
	err = s.stage(next, true, func(publish func() error) error { return state.patch(p, publish) })
	if err != nil {
		return "", err
	}
	return next.Revision, nil
}

func yamlField(root *yaml.Node, key string) *yaml.Node {
	for i := 0; i < len(root.Content); i += 2 {
		if root.Content[i].Value == key {
			return root.Content[i+1]
		}
	}
	return nil
}

func setYAMLField(root *yaml.Node, key string, value *yaml.Node) {
	for i := 0; i < len(root.Content); i += 2 {
		if root.Content[i].Value == key {
			root.Content[i+1] = value
			return
		}
	}
	root.Content = append(root.Content, &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: key}, value)
}
