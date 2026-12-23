package cxcore

import (
	"bytes"
	"encoding/json"
	"io"
	"testing"
	"time"

	"github.com/gobwas/ws"
	"github.com/metacubex/mihomo/log"
)

func TestConsoleStreamsReleaseOnTabHide(t *testing.T) {
	_, ctrl, secret := startControlTestCore(t, "")
	for _, path := range []string{"/cx/traffic", "/cx/logs", "/cx/network"} {
		t.Run(path, func(t *testing.T) {
			dialer := ws.Dialer{Timeout: 3 * time.Second}
			conn, buffered, _, err := dialer.Dial(t.Context(), "ws://"+ctrl+path+"?token="+secret)
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			if err := conn.SetDeadline(time.Now().Add(4 * time.Second)); err != nil {
				t.Fatal(err)
			}
			var reader io.Reader = conn
			if buffered != nil {
				reader = buffered
				defer ws.PutReader(buffered)
			}
			read := func() ws.Frame {
				t.Helper()
				frame, err := ws.ReadFrame(reader)
				if err != nil {
					t.Fatal(err)
				}
				return frame
			}
			if path == "/cx/logs" {
				log.Debugln("not a display event")
				log.Infoln("visible log")
			}
			frame := read()
			var sample map[string]any
			if frame.Header.OpCode != ws.OpText || json.Unmarshal(frame.Payload, &sample) != nil {
				t.Fatalf("expected JSON sample: %s", frame.Payload)
			}
			switch path {
			case "/cx/logs":
				if sample["type"] != "info" || sample["payload"] != "visible log" {
					t.Fatalf("unexpected log: %v", sample)
				}
			case "/cx/traffic":
				for _, name := range []string{"up", "down", "upTotal", "downTotal"} {
					if _, ok := sample[name].(float64); !ok {
						t.Fatalf("missing counter %q: %v", name, sample)
					}
				}
			case "/cx/network":
				if _, ok := sample["revision"].(float64); !ok {
					t.Fatalf("missing network revision: %v", sample)
				}
			}
			body := ws.NewCloseFrameBody(ws.StatusNormalClosure, "hidden")
			if err := ws.WriteFrame(conn, ws.MaskFrame(ws.NewCloseFrame(body))); err != nil {
				t.Fatal(err)
			}
			for {
				reply := read()
				if reply.Header.OpCode == ws.OpText {
					continue
				}
				if reply.Header.OpCode != ws.OpClose || !bytes.Equal(reply.Payload, body) {
					t.Fatal("expected close acknowledgment without another event")
				}
				break
			}
			if _, err := reader.Read(make([]byte, 1)); err != io.EOF {
				t.Fatalf("server did not release stream: %v", err)
			}
		})
	}
}
