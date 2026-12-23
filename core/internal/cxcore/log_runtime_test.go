//go:build cx_runtime

package cxcore

import (
	"testing"

	"github.com/metacubex/mihomo/log"
)

// ApplyConfig changes the global threshold while adapter finalizers can
// still call Debugln. Exercise both the public getter and the print path
// against the production runtime patch without relying on GC timing.
func TestRuntimeConcurrentLogLevel(t *testing.T) {
	defer log.SetLevel(log.Level())
	log.SetLevel(log.INFO)
	done := make(chan struct{})
	go func() {
		defer close(done)
		for range 128 {
			log.SetLevel(log.WARNING)
			log.SetLevel(log.SILENT)
		}
	}()
	for range 128 {
		log.Debugln("closing test adapter")
		switch level := log.Level(); level {
		case log.INFO, log.WARNING, log.SILENT:
		default:
			t.Errorf("unexpected log level %d", level)
		}
	}
	<-done
	if got := log.Level(); got != log.SILENT {
		t.Fatalf("final log level %v, want silent", got)
	}
}
