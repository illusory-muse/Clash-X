// Package telemetry delivers push-only WebSocket samples independently of
// the engine and command transport. It owns an upgraded connection until exit.
package telemetry

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"time"

	"github.com/gobwas/ws"
)

func writeFrame(conn net.Conn, frame ws.Frame) error {
	if err := conn.SetWriteDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	return ws.WriteFrame(conn, frame)
}

func writeEvent(conn net.Conn, event any) error {
	payload, err := json.Marshal(event)
	if err != nil {
		return err
	}
	return writeFrame(conn, ws.NewTextFrame(payload))
}

// This stream is push-only. Only masked control frames (up to 125 bytes)
// are expected from the client. All writes belong to the event loop.
func readControls(reader io.Reader, replies chan<- ws.Frame, done <-chan struct{}) {
	defer close(replies)
	for {
		h, err := ws.ReadHeader(reader)
		if err != nil || !h.OpCode.IsControl() || ws.CheckHeader(h, ws.StateServerSide) != nil {
			return
		}
		payload := make([]byte, h.Length)
		if _, err := io.ReadFull(reader, payload); err != nil {
			return
		}
		ws.Cipher(payload, h.Mask, 0)
		var reply ws.Frame
		switch h.OpCode {
		case ws.OpPong:
			continue
		case ws.OpPing:
			reply = ws.NewPongFrame(payload)
		case ws.OpClose:
			if len(payload) == 1 || (len(payload) > 1 && ws.CheckCloseFrameData(ws.ParseCloseFrameData(payload)) != nil) {
				return
			}
			reply = ws.NewCloseFrame(payload)
		}
		select {
		case replies <- reply:
		case <-done:
			return
		}
		if h.OpCode == ws.OpClose {
			return
		}
	}
}

// Serve processes control frames even when there is no next sample.
func Serve[T any](ctx context.Context, conn net.Conn, reader io.Reader, events <-chan T, initial any, sample func(T) any) {
	defer conn.Close()
	done := make(chan struct{})
	defer close(done)
	replies := make(chan ws.Frame)
	go readControls(reader, replies, done)
	if initial != nil && writeEvent(conn, initial) != nil {
		return
	}
	for {
		select {
		case <-ctx.Done():
			return
		case reply, ok := <-replies:
			if !ok || writeFrame(conn, reply) != nil || reply.Header.OpCode == ws.OpClose {
				return
			}
		case event, ok := <-events:
			if !ok || writeEvent(conn, sample(event)) != nil {
				return
			}
		}
	}
}
