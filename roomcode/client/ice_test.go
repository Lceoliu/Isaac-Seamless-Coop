package client

import (
	"context"
	"net"
	"net/http"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"testing"
	"time"
)

func TestICECarrier(t *testing.T) {
	for _, family := range []string{"udp4", "udp6"} {
		t.Run(family, func(t *testing.T) {
			local := netip.MustParseAddr("127.0.0.1")
			key := wire.Key()
			open := func(id byte) *Client {
				ctx, cancel := context.WithCancel(context.Background())
				u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
				if e != nil {
					cancel()
					t.Fatal(e)
				}
				c := &Client{ctx: ctx, stop: cancel, u: u, srv: netip.MustParseAddrPort("127.0.0.1:3479"), http: &http.Client{}, cred: wire.Cred{Room: 99, Slot: id}, auth: wire.Random(32), peers: map[byte]*edge{}, in: make(chan incoming, 8)}
				t.Cleanup(c.Close)
				if family == "udp6" {
					c.u6, e = net.ListenUDP("udp6", &net.UDPAddr{IP: net.IPv6loopback})
					if e != nil {
						t.Skip(e)
					}
				}
				c.openICE(local)
				return c
			}
			h, g := open(1), open(2)
			pair := func(c, dst *Client) {
				id := dst.cred.Slot
				n := &edge{key: key, pub: c.u.LocalAddr().(*net.UDPAddr).AddrPort(), c: wire.Cipher(wire.Bytes(key)), pending: map[uint64]sent{}}
				c.peers[id] = n
				p := wire.Peer{Slot: id}
				if family == "udp4" {
					p.ICE4 = dst.ice.v4.LocalAddr().String()
				} else {
					n.v6 = dst.u6.LocalAddr().(*net.UDPAddr).AddrPort()
					p.ICE6 = dst.ice.v6
				}
				c.Lock()
				c.syncICE(n, p)
				c.Unlock()
				c.wg.Add(1)
				go c.tick()
			}
			pair(h, g)
			pair(g, h)
			wait := time.Now().Add(9 * time.Second)
			for time.Now().Before(wait) {
				if h.Send(2, []byte("world")) && g.Send(1, []byte("input")) {
					for _, c := range []*Client{h, g} {
						select {
						case m := <-c.in:
							if (m.from == 1 && string(m.b) != "world") || (m.from == 2 && string(m.b) != "input") {
								t.Fatal("bad delivery")
							}
						case <-time.After(2 * time.Second):
							t.Fatal("timeout")
						}
					}
					if h.Stats()[2].Mode != "direct-ice"+family[3:] || g.Stats()[1].Mode != h.Stats()[2].Mode {
						t.Fatal(h.Stats(), g.Stats())
					}
					t.Log("verified", h.Stats()[2].Mode)
					return
				}
				time.Sleep(25 * time.Millisecond)
			}
			for _, c := range []*Client{h, g} {
				c.Lock()
				t.Log(c.iceErr)
				c.Unlock()
			}
			t.Fatal("ICE path failed", h.Stats(), g.Stats())
		})
	}
}
