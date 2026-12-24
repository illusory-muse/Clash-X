package cxcore

import (
	"errors"
	"testing"
)

// A cold VPN restore registers the VpnService callbacks before the
// engine starts. concord drops a host registered before concord_start,
// which left every outbound socket unprotected and all nodes timing
// out until a manual restart, so registration must start the core first.
func TestRegisterPlatformHostStartsCoreFirst(t *testing.T) {
	var order []string
	err := registerPlatformHost(true,
		func() error { order = append(order, "start"); return nil },
		func() int32 { order = append(order, "set"); return 0 })
	if err != nil {
		t.Fatal(err)
	}
	if len(order) != 2 || order[0] != "start" || order[1] != "set" {
		t.Fatalf("registration order = %v, want [start set]", order)
	}
}

func TestRegisterPlatformHostClearDoesNotStartCore(t *testing.T) {
	started := false
	err := registerPlatformHost(false,
		func() error { started = true; return nil },
		func() int32 { return 0 })
	if err != nil {
		t.Fatal(err)
	}
	if started {
		t.Fatal("clearing the host started the core")
	}
}

func TestRegisterPlatformHostReportsRejection(t *testing.T) {
	if err := registerPlatformHost(true,
		func() error { return nil },
		func() int32 { return -1 }); err == nil {
		t.Fatal("rejected registration reported as success")
	}
	boom := errors.New("boom")
	called := false
	err := registerPlatformHost(true,
		func() error { return boom },
		func() int32 { called = true; return 0 })
	if !errors.Is(err, boom) || called {
		t.Fatalf("start failure = %v (set called: %v), want boom without set", err, called)
	}
}
