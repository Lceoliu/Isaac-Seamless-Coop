package client

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"strings"
	"testing"
	"time"
)

// Both public paths are black holes. Only the host gateway has a lease.
// The host has to learn the guest's source from an authenticated check.
type localService struct {
	slot                 byte
	key, host, blackhole string
}

func (s localService) RoundTrip(r *http.Request) (*http.Response, error) {
	body := "{}"
	switch r.URL.Path {
	case "/v1/open":
		b, _ := json.Marshal(wire.Cred{Room: 21, Slot: s.slot, Key: s.key, Code: "LOCAL"})
		body = string(b)
	case "/v1/peers":
		mapped := ""
		if s.slot == 2 {
			mapped = s.host
		}
		body = fmt.Sprintf("{\"Auto\":true,\"Peers\":[{\"Slot\":%d,\"Key\":%q,\"Public\":%q,\"Mapped\":%q}]}", 3-s.slot, s.key, s.blackhole, mapped)
	}
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
}
func TestOneSidedGateway(t *testing.T) {
	sock := func() *net.UDPConn {
		u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { u.Close() })
		return u
	}
	host, guest, cloud, drop := sock(), sock(), sock(), sock()
	key := wire.Key()
	run := func(slot byte, u *net.UDPConn) *Client {
		ctx, stop := context.WithCancel(context.Background())
		c := &Client{u: u, srv: cloud.LocalAddr().(*net.UDPAddr).AddrPort(), ctx: ctx, stop: stop,
			http:  &http.Client{Transport: localService{slot, key, host.LocalAddr().String(), drop.LocalAddr().String()}},
			peers: map[byte]*edge{}, in: make(chan incoming, 16)}
		c.wg.Add(3)
		go c.read()
		go c.control("LOCAL")
		go c.tick()
		t.Cleanup(c.Close)
		return c
	}
	h, g := run(1, host), run(2, guest)
	var b [128]byte
	deadline := time.Now().Add(3400 * time.Millisecond)
	for time.Now().Before(deadline) {
		if h.Send(2, []byte("world")) && g.Send(1, []byte("input")) {
			time.Sleep(20 * time.Millisecond)
			from, n := h.Read(b[:])
			if from != 2 || string(b[:n]) != "input" {
				t.Fatal("missing input")
			}
			from, n = g.Read(b[:])
			if from != 1 || string(b[:n]) != "world" {
				t.Fatal("missing world")
			}
			t.Log("bidirectional: input + world, no public path")
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatal("no bidirectional path")
}

func TestLearnedSourceSurvivesRefresh(t *testing.T) {
	u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if e != nil {
		t.Fatal(e)
	}
	defer u.Close()
	p := netip.MustParseAddrPort("127.0.0.1:42627")
	real := u.LocalAddr().(*net.UDPAddr).AddrPort()
	n := &edge{pub: p, c: wire.Cipher(wire.Random(32)), pending: map[uint64]sent{}}
	c := Client{u: u, auth: wire.Random(32), cred: wire.Cred{Slot: 1, Room: 7}, peers: map[byte]*edge{2: n}}
	c.onPacket(wire.Seal(n.c, wire.Prefix(wire.Probe, 2, 1, 7, 1), make([]byte, 8)), real)
	if n.pub != p {
		t.Fatal("peer-reflexive address overwrote registered public endpoint")
	}
	for _, q := range n.pending {
		if q.addr == real {
			return
		}
	}
	t.Fatal("missing immediate return-path check")
}
