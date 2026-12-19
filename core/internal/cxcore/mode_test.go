package cxcore

import (
	"bytes"
	"strings"
	"testing"

	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/tunnel"
)

type modeTestRecorder struct {
	header http.Header
	body   bytes.Buffer
	code   int
}

func (r *modeTestRecorder) Header() http.Header { return r.header }
func (r *modeTestRecorder) WriteHeader(code int) { r.code = code }
func (r *modeTestRecorder) Write(p []byte) (int, error) {
	if r.code == 0 {
		r.code = http.StatusOK
	}
	return r.body.Write(p)
}

func TestHandleMode(t *testing.T) {
	previous := tunnel.Mode()
	t.Cleanup(func() { tunnel.SetMode(previous) })

	req, err := http.NewRequest(http.MethodPost, "/cx/mode", strings.NewReader(`{"mode":"direct"}`))
	if err != nil {
		t.Fatal(err)
	}
	rec := &modeTestRecorder{header: http.Header{}}
	handleMode(rec, req)
	if rec.code != 200 {
		t.Fatalf("status = %d, body = %s", rec.code, rec.body.String())
	}
	if tunnel.Mode() != tunnel.Direct {
		t.Fatalf("mode = %v, want direct", tunnel.Mode())
	}

	bad, err := http.NewRequest(http.MethodPost, "/cx/mode", strings.NewReader(`{"mode":"nope"}`))
	if err != nil {
		t.Fatal(err)
	}
	badRec := &modeTestRecorder{header: http.Header{}}
	handleMode(badRec, bad)
	if badRec.code != 400 {
		t.Fatalf("invalid mode status = %d, want 400", badRec.code)
	}
	if tunnel.Mode() != tunnel.Direct {
		t.Fatalf("invalid request changed mode to %v", tunnel.Mode())
	}
}
