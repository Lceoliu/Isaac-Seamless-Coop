package main

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"testing"
	"time"
)

func TestAdditionalCandidates(t *testing.T) {
	roomID := uint64(71)
	r := &room{id: roomID}
	r.m[1] = &member{secret: "host", addr: netip.MustParseAddrPort("203.0.113.8:32000"), local: netip.MustParseAddrPort("192.168.1.12:44000")}
	r.m[2] = &member{secret: "guest", addr: netip.MustParseAddrPort("203.0.113.8:44090"), local: netip.MustParseAddrPort("192.168.9.15:40001")}
	s := &server{rooms: map[uint64]*room{roomID: r}}
	poll := func(req wire.Poll) wire.Peer {
		b, err := json.Marshal(req)
		if err != nil {
			t.Fatal(err)
		}
		q := httptest.NewRequest("POST", "/v1/peers", bytes.NewReader(b))
		q.Header.Set("Authorization", "Bearer "+r.m[req.Slot].secret)
		w := httptest.NewRecorder()
		s.ServeHTTP(w, q)
		var v wire.View
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &v) != nil || len(v.Peers) != 1 {
			t.Fatal(w.Code, w.Body.String())
		}
		return v.Peers[0]
	}
	host := wire.Poll{Room: roomID, Slot: 1, Auto: true, Mapped: "10.19.73.180:34567", IPv6: "[2001:db8:2::12]:44000"}
	guest := wire.Poll{Room: roomID, Slot: 2, Auto: true, IPv6: "[2001:db8:3::23]:40001"}
	poll(host)
	if p := poll(wire.Poll{Room: roomID, Slot: 2}); p.Auto || p.Mapped != "" || p.IPv6 != "" || p.Public == "" {
		t.Fatal("legacy", p)
	}
	if p := poll(guest); !p.Auto || p.Mapped != host.Mapped || p.IPv6 != host.IPv6 || p.LAN != "" {
		t.Fatal("same exit, different routers", p)
	}
	host.ICE, guest.ICE = true, true
	host.ICELAN, guest.ICELAN = 44006, 40005
	poll(host)
	if p := poll(guest); p.ICELAN != 0 {
		t.Fatal("different LAN received ICE port")
	}
	r.m[2].local = netip.MustParseAddrPort("192.168.1.14:40001")
	if p := poll(guest); p.ICELAN != host.ICELAN || p.LAN != r.m[1].local.String() {
		t.Fatal("missing LAN ICE candidate")
	}
	guest.ICE = false
	if p := poll(guest); p.ICELAN != 0 {
		t.Fatal("legacy ICE leakage")
	}
	guest.ICE = true
	r.m[2].addr = netip.MustParseAddrPort("198.51.100.18:44001")
	if p := poll(guest); p.ICELAN != 0 {
		t.Fatal("different exit received ICE port")
	}
	if p := poll(guest); p.Mapped != "" || p.IPv6 != host.IPv6 {
		t.Fatal("unrelated exit", p)
	}
	guest.Mapped = "10.19.84.12:40001"
	if p := poll(guest); p.Mapped != "" {
		t.Fatal("overlapping private networks", p)
	}
	guest.Mapped = "10.23.84.12:40001"
	if p := poll(guest); p.Mapped != "" {
		t.Fatal("other private network", p)
	}
	host.Mapped = "203.0.113.8:40961"
	poll(host)
	if p := poll(guest); p.Mapped != host.Mapped {
		t.Fatal("public lease", p)
	}
	r.m[1].candidatesAt = time.Now().Add(-7 * time.Second)
	if p := poll(guest); p.Auto || p.Mapped != "" || p.IPv6 != "" {
		t.Fatal("stale", p)
	}
	for _, bad := range []string{"127.0.0.1:9000", "10.19.73.180:53", "203.0.113.9:5555", "[::1]:4000", "[fd00::1]:5000", "[fe80::1]:5000", "[2001:db8::2]:80", "[::ffff:10.19.73.180]:5555"} {
		host.Mapped, host.IPv6 = bad, bad
		poll(host)
		if p := poll(guest); p.Mapped != "" || p.IPv6 != "" {
			t.Fatal("bad address", bad, p)
		}
	}
}

func TestICESocketRegistration(t *testing.T) {
	key := wire.Random(32)
	native := netip.MustParseAddrPort("203.0.113.20:30001")
	mapped := netip.MustParseAddrPort("203.0.113.20:30002")
	m := &member{addr: native, key: key}
	r := &room{id: 88}
	r.m[1] = m
	s := &server{rooms: map[uint64]*room{88: r}, secret: wire.Random(32)}
	register := func(seq uint64, cookie []byte) []byte {
		b := wire.Sign(key, append(wire.Prefix(wire.ICERegister, 1, 0, 88, seq), cookie...))
		out, _ := s.packet(b, mapped)
		return out
	}
	challenge := register(1, make([]byte, 16))
	if !wire.Verify(key, challenge) || m.ice4.IsValid() {
		t.Fatal("ICE registration without proof")
	}
	cookie := challenge[wire.Header : wire.Header+16]
	register(1, cookie)
	if m.ice4.IsValid() {
		t.Fatal("replayed challenge")
	}
	register(2, cookie)
	if m.addr != native || m.ice4 != mapped || m.iceSeen.IsZero() {
		t.Fatal("registration clobbered game path")
	}
}
