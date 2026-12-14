package main

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"testing"
)

func TestRelayIsolation(t *testing.T) {
	r := &room{id: 81}
	h := netip.MustParseAddrPort("192.0.2.1:45012")
	a := netip.MustParseAddrPort("198.51.100.7:44502")
	b := netip.MustParseAddrPort("198.51.100.7:44608")
	for i, ep := range []netip.AddrPort{h, a, b} {
		r.m[i+1] = &member{key: wire.Random(32), addr: ep, fallback: true}
	}
	s := &server{rooms: map[uint64]*room{r.id: r}}
	makePacket := func(from, to byte, seq uint64) []byte {
		peer := wire.Cipher(wire.Random(32))
		return wire.Sign(r.m[from].key, wire.Seal(peer, wire.Prefix(wire.RelayData, from, to, r.id, seq), make([]byte, 1200)))
	}
	reject := func(p []byte, src netip.AddrPort) {
		if packet, _ := s.packet(p, src); packet != nil {
			t.Fatal("forwarded unauthorized packet")
		}
	}
	p := makePacket(2, 1, 1)
	reject(p, b)
	reject(makePacket(2, 3, 2), a)
	reject(makePacket(1, 1, 3), h)
	corrupt := append([]byte(nil), p...)
	corrupt[len(corrupt)-1] ^= 1
	reject(corrupt, a)
	r.m[1].fallback = false
	reject(p, a)
	r.m[1].fallback = true
	s.noRelay = true
	reject(p, a)
	s.noRelay = false
	if out, to := s.packet(p, a); to != h || len(out) != len(p) || !wire.Verify(r.m[1].key, out) {
		t.Fatal("missing authenticated return")
	}
	reject(p, a)
	r.m[2].fallback = false
	reject(makePacket(1, 2, 4), h)
}

func TestLegacyAndNewNegotiation(t *testing.T) {
	s := &server{rooms: map[uint64]*room{}, byCode: map[string]*room{}, secret: wire.Random(32)}
	post := func(path string, v any, key string, dst any) {
		body, err := json.Marshal(v)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest("POST", "/v1/"+path, bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+key)
		w := httptest.NewRecorder()
		s.ServeHTTP(w, req)
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), dst) != nil {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	var h, g, old wire.Cred
	post("open", wire.Request{Fallback: true}, "", &h)
	post("open", wire.Request{Fallback: true, Code: h.Code}, "", &g)
	post("open", wire.Request{DirectOnly: true, Code: h.Code}, "", &old)
	if !h.Fallback || !g.Fallback || old.Fallback {
		t.Fatal("wrong capabilities")
	}
	var v wire.View
	post("peers", h, h.Key, &v)
	if len(v.Peers) != 1 || !v.Peers[0].Fallback || !v.Peers[0].Stream || v.Peers[0].Public != "" {
		t.Fatal("missing TLS-only member")
	}
	r := s.rooms[h.Room]
	r.m[1].addr = netip.MustParseAddrPort("192.0.2.55:44880")
	r.m[3].addr = netip.MustParseAddrPort("192.0.2.56:44881")
	post("peers", old, old.Key, &v)
	if len(v.Peers) != 1 || v.Peers[0].Fallback || v.Peers[0].Stream || v.Peers[0].Public == "" {
		t.Fatal("legacy peer did not stay direct", v)
	}
}
