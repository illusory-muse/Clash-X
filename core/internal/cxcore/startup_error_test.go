package cxcore

import (
	"errors"
	"fmt"
	"testing"
)

func TestStartupFailureKind(t *testing.T) {
	if got := StartupFailureKind(nil); got != "" {
		t.Fatalf("nil kind = %q", got)
	}
	if got := StartupFailureKind(fmt.Errorf("wrapped: %w", errInvalidProfiles)); got != StartupFailureConfig {
		t.Fatalf("invalid profiles kind = %q", got)
	}
	if got := StartupFailureKind(wrapConfigStartup(errors.New("bad"))); got != StartupFailureConfig {
		t.Fatalf("wrapped config kind = %q", got)
	}
	if got := StartupFailureKind(errors.New("port in use")); got != StartupFailureEnvironment {
		t.Fatalf("default kind = %q", got)
	}
}
