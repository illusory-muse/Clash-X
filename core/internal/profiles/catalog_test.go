package profiles

import (
	"errors"
	"testing"
	"time"
)

func source(id, url string) Profile {
	return Profile{
		ID: id, Name: id, URL: &url, RawYAML: "rules: ['MATCH,DIRECT']",
		UpdatedAt: time.Date(2026, 1, 2, 8, 0, 0, 0, time.FixedZone("UTC+8", 8*3600)),
	}
}

func saved() State {
	return State{
		Catalog: Catalog{
			Revision: "r1", ActiveID: "a",
			Profiles: []Profile{source("a", ""), source("b", "")},
		},
		Runtime: "mode: rule",
	}
}

func TestValidateStored(t *testing.T) {
	policy := Policy{MaxRuntime: 128}
	for name, corrupt := range map[string]func(*State){
		"initial revision":         func(s *State) { s.Revision = "0" },
		"missing profile":          func(s *State) { s.ActiveID = "other" },
		"duplicate ID":             func(s *State) { s.Profiles[1].ID = "a" },
		"missing URL":              func(s *State) { s.Profiles[0].URL = nil },
		"missing runtime":          func(s *State) { s.Runtime = "" },
		"invalid inactive profile": func(s *State) { s.Profiles[1].RawYAML += "\n---\nfoo: bar" },
	} {
		t.Run(name, func(t *testing.T) {
			state := saved()
			corrupt(&state)
			if err := policy.ValidateStored(&state); !errors.Is(err, ErrInvalid) {
				t.Fatalf("accepted damaged state: %v", err)
			}
		})
	}
}

func TestChangePreservesPreviousSnapshotAndInput(t *testing.T) {
	current := saved()
	policy := Policy{MaxRuntime: 128}
	replacement := source("a", "")
	replacement.Name = "renamed"
	req := Change{Revision: "r1", ActiveID: &current.ActiveID, Profile: &replacement}
	next, err := policy.Change(current, req, "r2")
	if err != nil {
		t.Fatal(err)
	}
	*replacement.URL = "https://example.invalid/sub"
	if current.Profiles[0].Name != "a" || current.Revision != "r1" || !current.ActiveLocal() {
		t.Fatal("candidate changed the previous snapshot")
	}
	if !next.ActiveLocal() || next.Revision != "r2" || next.Profiles[0].Name != "renamed" || next.Runtime != current.Runtime {
		t.Fatal("renaming changed runtime or handed ownership of the URL to the caller")
	}
	if next.Profiles[0].UpdatedAt.Location() != time.UTC || replacement.UpdatedAt.Location() == time.UTC {
		t.Fatal("only the candidate timestamp should be normalized")
	}
	if _, err := policy.Change(next, req, "r3"); !errors.Is(err, ErrRevision) {
		t.Fatalf("stale edit not rejected before validation: %v", err)
	}
}

func TestChangeRequiresRuntimeForTrustOrSelectionChange(t *testing.T) {
	current := saved()
	policy := Policy{
		ValidURL:          func(string) bool { return true },
		ValidSubscription: func(map[string]any) bool { return true },
		MaxRuntime:        128,
	}
	sub := source("a", "https://example.invalid/sub")
	id := "b"
	payload := "mode: global"
	for name, req := range map[string]Change{
		"local to subscription": {ActiveID: &current.ActiveID, Profile: &sub},
		"delete and switch":     {ActiveID: &id, DeleteID: &current.ActiveID},
	} {
		t.Run(name, func(t *testing.T) {
			req.Revision = current.Revision
			if _, err := policy.Change(current, req, "r2"); !errors.Is(err, ErrMissingRuntime) {
				t.Fatalf("accepted without apply: %v", err)
			}
			req.Payload = &payload
			next, err := policy.Change(current, req, "r2")
			if err != nil || next.Runtime != payload || next.ActiveID != *req.ActiveID {
				t.Fatalf("failed apply: %v", err)
			}
			if err := policy.ValidateStored(&next); err != nil {
				t.Fatalf("cannot reload candidate: %v", err)
			}
		})
	}
}

func TestTemporaryOverrideKeepsDefaultUntilApply(t *testing.T) {
	old := saved()
	next := saved()
	next.Revision, next.ActiveID, next.Runtime = "r2", "", ""
	next.Profiles[0].Name = "renamed"
	durable, err := Persisted(&old, next, false)
	if err != nil || durable.ActiveID != "a" || durable.Runtime != old.Runtime || durable.Revision != "r2" || durable.Profiles[0].Name != "renamed" {
		t.Fatalf("metadata edit replaced startup selection: %v", err)
	}
	next.Profiles = next.Profiles[1:]
	if _, err := Persisted(&old, next, false); !errors.Is(err, ErrMissingRuntime) {
		t.Fatalf("deletion invalidated saved default: %v", err)
	}
	next.ActiveID, next.Runtime = "b", "mode: global"
	if durable, err := Persisted(&old, next, true); err != nil || durable.ActiveID != "b" || durable.Runtime != next.Runtime {
		t.Fatalf("explicit apply did not replace default: %v", err)
	}
}
