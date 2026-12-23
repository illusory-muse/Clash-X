package telemetry

import (
	"bytes"
	"testing"

	"github.com/gobwas/ws"
)

func TestNetworkStreamControlsRespectWebSocketFraming(t *testing.T) {
	var buffer bytes.Buffer
	ping := []byte{0x88, 0x08, 0xf8, 0, 9}
	for _, frame := range []ws.Frame{ws.NewPingFrame(ping), ws.NewPongFrame([]byte{0x88}), ws.NewCloseFrame(nil)} {
		if err := ws.WriteFrame(&buffer, ws.MaskFrame(frame)); err != nil {
			t.Fatal(err)
		}
	}
	replies := make(chan ws.Frame, 3)
	readControls(&buffer, replies, make(chan struct{}))
	reply := <-replies
	if reply.Header.OpCode != ws.OpPong || !bytes.Equal(reply.Payload, ping) {
		t.Fatal("ping payload misread as a close frame")
	}
	if (<-replies).Header.OpCode != ws.OpClose {
		t.Fatal("close not acknowledged")
	}
	if _, ok := <-replies; ok {
		t.Fatal("read past close")
	}
}
