package client

import (
	"net"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"testing"
	"time"
)

// Observe the socket, not a statistics counter: an unavailable path must not
// send even one ENet payload or standby probe to the signaling server.
func TestNoCloudDatagramWithoutDirectPath(t *testing.T) {
	listen := func() *net.UDPConn {
		u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { u.Close() })
		return u
	}
	cloud, player := listen(), listen()
	dst := cloud.LocalAddr().(*net.UDPAddr).AddrPort()
	c := Client{u: player, srv: dst, auth: wire.Random(32), cred: wire.Cred{Room: 7, Slot: 1}, peers: map[byte]*edge{2: {c: wire.Cipher(wire.Random(32))}}}
	if c.Send(2, []byte("ENet")) || c.emit(c.peers[2], wire.Probe, 2, []byte("probe"), netip.AddrPort{}) || c.emit(c.peers[2], wire.Data, 2, []byte("ENet"), dst) {
		t.Fatal("cloud send accepted")
	}
	var packet [wire.Max]byte
	cloud.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
	if _, _, err := cloud.ReadFromUDP(packet[:]); err == nil {
		t.Fatal("unexpected datagram reached cloud")
	} else if e, ok := err.(net.Error); !ok || !e.Timeout() {
		t.Fatal(err)
	}
}
