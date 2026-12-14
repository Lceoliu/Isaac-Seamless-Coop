package main

import (
	"bytes"
	"crypto/subtle"
	"net/http"
	"net/netip"
	"strconv"
	"time"

	"github.com/coder/websocket"
	"seamlesscoop/roomcode/wire"
)

type relayState struct {
	stream *wire.Stream
	rx     wire.Window
	second int64
	sent   int
}

func (r *relayState) close() {
	if r.stream != nil {
		r.stream.Stop()
		r.stream = nil
	}
}
func (r *room) closeStreams() {
	for _, m := range r.m {
		if m != nil {
			m.relay.close()
		}
	}
}

// Caller holds the room lock. The destination is a registered member, never
// an IP supplied by a sender. The room owner is one end of every edge.
func (s *server) forward(b []byte, source netip.AddrPort, stream *wire.Stream) (out []byte, to netip.AddrPort) {
	if s.noRelay || !wire.IsRelay(b) {
		return
	}
	r := s.rooms[wire.Number(b[8:])]
	from, id := b[5], b[6]
	if r == nil || from == 0 || id == 0 || from > maxMembers || id > maxMembers || from == id || (from != 1 && id != 1) {
		return
	}
	src, dst := r.m[from], r.m[id]
	if src == nil || dst == nil || !src.fallback || !dst.fallback {
		return
	}
	if stream == nil {
		if !source.IsValid() || src.addr != source || !dst.addr.IsValid() {
			return
		}
	} else if src.relay.stream != stream || dst.relay.stream == nil {
		return
	}
	if !wire.Verify(src.key, b) || !src.relay.rx.Accept(wire.Number(b[16:])) {
		return
	}
	// Cap each guest's uplink and give the host one budget per remote slot.
	state := &src.relay
	sec := time.Now().Unix()
	if state.second != sec {
		state.sent = 0
		state.second = sec
	}
	limit := 512 * 1024
	if from == 1 {
		limit *= maxMembers - 1
	}
	if state.sent+len(b) > limit {
		return
	}
	state.sent += len(b)
	frame := wire.Sign(dst.key, bytes.Clone(b[:len(b)-16]))
	if stream != nil {
		dst.relay.stream.Send(frame)
		return
	}
	return frame, dst.addr
}

// TLS-only fallback shares the existing HTTPS port and bearer credentials.
// Never allow a new connection to inherit a slot after leave or expiry.
func (s *server) serveStream(w http.ResponseWriter, req *http.Request) {
	roomID, err := strconv.ParseUint(req.Header.Get("X-SC-Room"), 10, 64)
	id, slotErr := strconv.ParseUint(req.Header.Get("X-SC-Slot"), 10, 8)
	if err != nil || slotErr != nil || id < 1 || id > maxMembers || req.TLS == nil || s.noRelay {
		http.Error(w, "invalid relay request", http.StatusForbidden)
		return
	}
	s.Lock()
	r := s.rooms[roomID]
	var m *member
	if r != nil {
		m = r.m[id]
	}
	ok := m != nil && m.fallback && subtle.ConstantTimeCompare([]byte(req.Header.Get("Authorization")), []byte("Bearer "+m.secret)) == 1
	s.Unlock()
	if !ok {
		http.Error(w, "expired", http.StatusForbidden)
		return
	}
	conn, err := websocket.Accept(w, req, nil)
	if err != nil {
		return
	}
	stream := wire.NewStream(req.Context())
	s.Lock()
	if s.rooms[roomID] != r || r.m[id] != m {
		s.Unlock()
		stream.Stop()
		conn.CloseNow()
		return
	}
	m.relay.close()
	m.relay.stream = stream
	s.Unlock()
	stream.Run(conn, func(frame []byte) {
		s.Lock()
		s.forward(frame, netip.AddrPort{}, stream)
		s.Unlock()
	})
	s.Lock()
	if m.relay.stream == stream {
		m.relay.stream = nil
	}
	s.Unlock()
}
