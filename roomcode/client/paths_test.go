package client

import (
	"context"
	"encoding/binary"
	"net"
	"net/http"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"testing"
	"time"
)

// The IPv6 socket must stay on the same authenticated edge, even though
// the signaling service and public IPv4 candidate are IPv4-only.
func TestV6PathWhenV4Blocked(t *testing.T) {
	key := wire.Random(32)
	run := func(slot byte) *Client {
		u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if e != nil {
			t.Fatal(e)
		}
		v6, e := net.ListenUDP("udp6", &net.UDPAddr{IP: net.IPv6loopback})
		if e != nil {
			u.Close()
			t.Skip(e)
		}
		ctx, cancel := context.WithCancel(context.Background())
		c := &Client{ctx: ctx, stop: cancel, http: &http.Client{}, u: u, u6: v6, cred: wire.Cred{Room: 77, Slot: slot}, auth: wire.Random(32), peers: map[byte]*edge{}, in: make(chan incoming, 4)}
		t.Cleanup(c.Close)
		return c
	}
	h, g := run(1), run(2)
	start := func(src, dst *Client) {
		src.peers[dst.cred.Slot] = &edge{c: wire.Cipher(key), pending: map[uint64]sent{}, pub: src.u.LocalAddr().(*net.UDPAddr).AddrPort(), v6: dst.u6.LocalAddr().(*net.UDPAddr).AddrPort()}
		src.wg.Add(2)
		go src.readSocket(src.u6)
		go src.tick()
	}
	start(h, g)
	start(g, h)
	end := time.Now().Add(3 * time.Second)
	for time.Now().Before(end) {
		if h.Send(2, []byte("ipv6 world")) && g.Send(1, []byte("ipv6 input")) {
			for _, c := range []*Client{g, h} {
				select {
				case packet := <-c.in:
					if packet.from == c.cred.Slot || len(packet.b) != 10 {
						t.Fatal("bad data")
					}
				case <-time.After(time.Second):
					t.Fatal("IPv6 delivery failed")
				}
			}
			if h.Stats()[2].Mode != "direct-ipv6" || g.Stats()[1].Mode != "direct-ipv6" {
				t.Fatal("expected direct v6")
			}
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("no IPv6 path")
}

func TestRacingPongsAndUnverifiedData(t *testing.T) {
	u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if e != nil {
		t.Fatal(e)
	}
	defer u.Close()
	a := u.LocalAddr().(*net.UDPAddr).AddrPort()
	b := netip.AddrPortFrom(netip.MustParseAddr("127.0.0.2"), a.Port())
	n := &edge{pub: b, mapped: a, c: wire.Cipher(wire.Random(32)), pending: map[uint64]sent{1: {time.Now(), a}, 2: {time.Now(), b}}}
	c := Client{auth: wire.Random(32), u: u, cred: wire.Cred{Room: 8, Slot: 1}, peers: map[byte]*edge{2: n}, in: make(chan incoming, 4)}
	pkt := func(k byte, seq uint64, src netip.AddrPort) {
		data := binary.BigEndian.AppendUint64(nil, seq)
		c.onPacket(wire.Seal(n.c, wire.Prefix(k, 2, 1, 8, seq), data), src)
	}
	pkt(wire.Pong, 1, a)
	pkt(wire.Pong, 2, b)
	pkt(wire.Data, 3, b)
	pkt(wire.Confirm, 4, b)
	if n.active.IsValid() || len(c.in) > 0 {
		t.Fatal("accepted a path not nominated")
	}
	pkt(wire.Confirm, 5, a)
	if n.active != a {
		t.Fatal("slower candidate displaced initial nomination")
	}
	pkt(wire.Data, 6, b)
	pkt(wire.Data, 7, a)
	pkt(wire.Data, 7, a)
	if len(c.in) != 1 {
		t.Fatal("accepted unselected endpoint or replay")
	}
}

// Host offers a faster candidate, but must not use it until the guest
// has independently verified the path. Deliver the real encrypted control
// packets over loopback and drop the first commit to exercise retry.
func TestUpgradeDuringPlay(t *testing.T) {
	key := wire.Random(32)
	open := func(id byte) *Client {
		u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { u.Close() })
		if e = u.SetReadDeadline(time.Now().Add(2 * time.Second)); e != nil {
			t.Fatal(e)
		}
		return &Client{auth: wire.Random(32), u: u, cred: wire.Cred{Room: 8, Slot: id}, peers: map[byte]*edge{}, in: make(chan incoming, 4)}
	}
	h, g := open(1), open(2)
	link := func(from, to *Client) *edge {
		dst := to.u.LocalAddr().(*net.UDPAddr).AddrPort()
		n := &edge{pub: netip.AddrPortFrom(netip.MustParseAddr("127.0.0.2"), dst.Port()), mapped: dst, c: wire.Cipher(key), pending: map[uint64]sent{}}
		from.peers[to.cred.Slot] = n
		n.activate(n.pub)
		n.switched = time.Now().Add(-5 * time.Second)
		for i := 0; i < 5; i++ {
			n.record(n.pub, time.Now(), 150000)
		}
		return n
	}
	a, b := link(h, g), link(g, h)
	recv := func(c *Client, k byte, drop bool) {
		var pkt [wire.Max]byte
		l, src, e := c.u.ReadFromUDPAddrPort(pkt[:])
		if e != nil {
			t.Fatal(e)
		}
		if pkt[4] != k {
			t.Fatalf("expected %d got %d", k, pkt[4])
		}
		if !drop {
			c.onPacket(pkt[:l], src)
		}
	}
	probe := func() {
		h.probe(a, 2, a.mapped, time.Now().Add(-8*time.Millisecond))
		recv(g, wire.Probe, false)
		recv(h, wire.Pong, false)
	}
	probe()
	probe()
	if s := h.Stats()[2]; s.DirectN != 5 || s.DirectP50us != 150000 || s.DirectP95us != 150000 || a.offer.IsValid() {
		t.Fatal(s)
	}
	probe()
	recv(g, wire.PathOffer, false)
	if a.active != a.pub || b.active != b.pub {
		t.Fatal("unverified switch")
	}
	// No guest return check yet: the first offer expires without a reply.
	a.offerAt = time.Now().Add(-2 * time.Second)
	g.probe(b, 1, b.mapped, time.Now())
	recv(h, wire.Probe, false)
	recv(g, wire.Pong, false)
	probe()
	recv(g, wire.PathOffer, false)
	if a.active != a.pub || b.active != b.pub {
		t.Fatal("switch before ready")
	}
	recv(h, wire.PathReady, false)
	recv(g, wire.Nominate, true)
	probe()
	recv(g, wire.Nominate, false)
	recv(h, wire.Confirm, false)
	if a.committing || a.active != a.mapped || b.active != b.mapped {
		t.Fatal("failed retry")
	}
	if s := h.Stats()[2]; s.Mode != "direct-mapped" || s.DirectN != 2 || s.DirectP95us >= 100000 {
		t.Fatal(s)
	}
	if !h.Send(2, []byte("world")) || !g.Send(1, []byte("input")) {
		t.Fatal("send")
	}
	recv(g, wire.Data, false)
	recv(h, wire.Data, false)
	if len(g.in) != 1 || len(h.in) != 1 || string((<-g.in).b) != "world" || string((<-h.in).b) != "input" {
		t.Fatal("missing game data")
	}
	a.expire(time.Now().Add(2 * time.Second))
	a.relay.allowed = true
	a.relay.ack = time.Now()
	if s := h.Stats()[2]; s.Mode != "relay-udp" || s.DirectN != 0 || s.DirectP50us != -1 || s.DirectP95us != -1 {
		t.Fatal(s)
	}
}

func TestUpgradeHysteresis(t *testing.T) {
	a := netip.MustParseAddrPort("127.0.0.1:33000")
	b := netip.MustParseAddrPort("[::1]:33000")
	n := edge{active: a}
	now := time.Now()
	for i := 0; i < 5; i++ {
		n.record(a, now, 100000)
	}
	for _, delay := range []int64{90000, 90000, 1000} {
		n.record(b, now, delay)
	}
	if n.better(b, now) {
		t.Fatal("single spike or marginal gain")
	}
	n.record(b, now, 12000)
	n.record(b, now, 10000)
	if !n.better(b, now) {
		t.Fatal("sustained improvement missed")
	}
	if n.better(b, now.Add(2*time.Second)) {
		t.Fatal("stale sample")
	}
	n.switched = now
	if n.better(b, now) {
		t.Fatal("no hold-down")
	}
}
