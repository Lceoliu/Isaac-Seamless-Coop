package main

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"testing"
)

func TestRoomIsolation(t *testing.T) {
	s := &server{rooms: map[uint64]*room{}, byCode: map[string]*room{}, secret: wire.Random(32)}
	post := func(path, key string, v any) (int, []byte) {
		b, _ := json.Marshal(v)
		q := httptest.NewRequest("POST", path, bytes.NewReader(b))
		q.Header.Set("Authorization", "Bearer "+key)
		w := httptest.NewRecorder()
		s.ServeHTTP(w, q)
		return w.Code, w.Body.Bytes()
	}
	open := func(req wire.Request) wire.Cred {
		st, b := post("/v1/open", "", req)
		if st != 200 {
			t.Fatal(st)
		}
		var c wire.Cred
		if e := json.Unmarshal(b, &c); e != nil {
			t.Fatal(e)
		}
		return c
	}
	if st, _ := post("/v1/open", "", wire.Request{}); st != 409 {
		t.Fatal("legacy auto relay client admitted")
	}
	if st, _ := post("/v1/open", "", wire.Request{Private: true, DirectOnly: true}); st != 409 {
		t.Fatal("private client would disclose an address")
	}
	host := open(wire.Request{DirectOnly: true})
	guest := open(wire.Request{Code: host.Code, DirectOnly: true})
	g2 := open(wire.Request{Code: host.Code, DirectOnly: true})
	_ = open(wire.Request{Code: host.Code, DirectOnly: true})
	for slot := 5; slot <= 10; slot++ {
		cred := open(wire.Request{Code: host.Code, DirectOnly: true})
		if int(cred.Slot) != slot {
			t.Fatalf("slot=%d, want %d", cred.Slot, slot)
		}
	}
	if st, _ := post("/v1/open", "", wire.Request{Code: host.Code, DirectOnly: true}); st != 409 {
		t.Fatal("eleventh member accepted")
	}
	if st, _ := post("/v1/peers", "wrong", host); st != 403 {
		t.Fatal("bearer required")
	}
	a := netip.MustParseAddrPort("192.0.2.1:50000")
	b := netip.MustParseAddrPort("198.51.100.3:40000")
	reg := func(c wire.Cred, src netip.AddrPort) {
		k := wire.Bytes(c.Key)
		p := wire.Sign(k, append(wire.Prefix(wire.Register, c.Slot, 0, c.Room, 1), make([]byte, 16)...))
		r, to := s.packet(p, src)
		if to != src || len(r) != len(p) || !wire.Verify(k, r) {
			t.Fatal("challenge proof")
		}
		p = wire.Sign(k, append(wire.Prefix(wire.Register, c.Slot, 0, c.Room, 2), r[wire.Header:len(r)-16]...))
		s.packet(p, src)
	}
	reg(host, a)
	reg(guest, b)
	st, body := post("/v1/peers", host.Key, host)
	var v wire.View
	json.Unmarshal(body, &v)
	if st != 200 || len(v.Peers) != 1 || v.Peers[0].Public != b.String() || v.Peers[0].LAN != "" {
		t.Fatal("direct endpoint missing")
	}
	wrap := func(to byte, seq uint64) []byte {
		inner := wire.Seal(wire.Cipher(wire.Bytes(v.Peers[0].Key)), wire.Prefix(wire.Data, guest.Slot, to, host.Room, seq), []byte("game"))
		return wire.Sign(wire.Bytes(guest.Key), append(wire.Prefix(wire.Relay, guest.Slot, to, host.Room, seq), inner...))
	}
	if r, _ := s.packet(wrap(g2.Slot, 3), b); r != nil {
		t.Fatal("guest-to-guest forwarding")
	}
	p := wrap(host.Slot, 4)
	if r, _ := s.packet(p, b); r != nil {
		t.Fatal("authenticated members must not be able to relay game traffic")
	}
	if r, _ := s.packet(p, b); r != nil {
		t.Fatal("relay replay")
	}
	if r, _ := s.packet(wrap(host.Slot, 5), a); r != nil {
		t.Fatal("unregistered source")
	}
	if st, _ := post("/v1/leave", host.Key, host); st != 204 || len(s.rooms) != 0 {
		t.Fatal("room not released")
	}
}
