package wire

import (
	"context"
	"time"

	"github.com/coder/websocket"
)

// Only these three types can cross the relay. One HMAC covers the
// peer-encrypted datagram on each hop; the relay never parses game data.
func IsRelay(b []byte) bool {
	return len(b) >= Header+32 && Valid(b) && (b[4] == RelayCheck || b[4] == RelayAck || b[4] == RelayData)
}

// Each side has one bounded writer. A slow connection must never block
// the game loop, the room lock or a different peer.
type Stream struct {
	ctx   context.Context
	Stop  context.CancelFunc
	queue chan []byte
}

func NewStream(parent context.Context) *Stream {
	ctx, cancel := context.WithCancel(parent)
	return &Stream{ctx: ctx, Stop: cancel, queue: make(chan []byte, 64)}
}
func (s *Stream) Send(b []byte) bool {
	select {
	case s.queue <- b:
		return true
	default:
		return false
	}
}
func (s *Stream) Run(conn *websocket.Conn, receive func([]byte)) {
	conn.SetReadLimit(Max)
	defer conn.CloseNow()
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer s.Stop()
		for {
			select {
			case <-s.ctx.Done():
				return
			case b := <-s.queue:
				ctx, cancel := context.WithTimeout(s.ctx, time.Second)
				err := conn.Write(ctx, websocket.MessageBinary, b)
				cancel()
				if err != nil {
					return
				}
			}
		}
	}()
	for {
		kind, b, err := conn.Read(s.ctx)
		if err != nil || kind != websocket.MessageBinary || !IsRelay(b) {
			break
		}
		receive(b)
	}
	s.Stop()
	<-done
}
