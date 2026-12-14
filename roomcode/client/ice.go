package client

import (
	"context"
	"encoding/hex"
	"errors"
	"net"
	"net/netip"
	"time"

	"github.com/pion/ice/v4"
	"seamlesscoop/roomcode/wire"
)

// A logical path, never a UDP destination. Each edge owns exactly one ICE
// connection. Normal probes, nomination, replay protection and wire AEAD
// apply identically to this transport.
var icePath = netip.AddrPortFrom(netip.IPv6Unspecified(), 1)

type icePool struct {
	mux ice.UDPMux
	v4  *iceSocket
	v6  uint16
}
type iceSocket struct {
	*net.UDPConn
	client *Client
}

// One reader per socket. Only the room service's signed address challenge
// belongs to the carrier. All other packets are consumed by Pion's UDPMux.
func (s *iceSocket) ReadFrom(b []byte) (int, net.Addr, error) {
	for {
		n, a, e := s.ReadFromUDPAddrPort(b)
		if e != nil {
			return 0, nil, e
		}
		c := s.client
		if a != c.srv {
			return n, net.UDPAddrFromAddrPort(a), nil
		}
		if n == wire.Header+32 && b[4] == wire.Challenge && wire.Verify(c.auth, b[:n]) &&
			b[6] == c.cred.Slot && wire.Number(b[8:]) == c.cred.Room {
			c.Lock()
			s.register(b[wire.Header : wire.Header+16])
			c.Unlock()
		}
	}
}
func (s *iceSocket) register(cookie []byte) {
	c := s.client
	b := wire.Sign(c.auth, append(c.header(wire.ICERegister, 0), cookie...))
	if _, e := s.WriteToUDPAddrPort(b, c.srv); e != nil {
		c.iceErr = "register: " + e.Error()
	}
}

// The ICE sockets are separate from the native ENet sockets. All nine
// peers share these listeners; each agent has unique directional credentials.
func (c *Client) openICE(local netip.Addr) {
	var sockets []ice.UDPMux
	for _, family := range []string{"udp4", "udp6"} {
		ip := local
		if family == "udp6" {
			if c.u6 == nil {
				continue
			}
			ip = c.u6.LocalAddr().(*net.UDPAddr).AddrPort().Addr()
		}
		u, e := net.ListenUDP(family, &net.UDPAddr{IP: ip.AsSlice()})
		if e != nil {
			c.iceErr = "listen: " + e.Error()
			continue
		}
		var sock net.PacketConn = u
		if family == "udp4" {
			c.ice.v4 = &iceSocket{u, c}
			sock = c.ice.v4
		} else {
			c.ice.v6 = u.LocalAddr().(*net.UDPAddr).AddrPort().Port()
		}
		sockets = append(sockets, ice.NewUDPMuxDefault(ice.UDPMuxParams{UDPConn: sock}))
	}
	if len(sockets) > 0 {
		c.ice.mux = ice.NewMultiUDPMuxDefault(sockets...)
	}
}

type iceLink struct {
	conn      *ice.Conn
	cancel    context.CancelFunc
	endpoints [3]netip.AddrPort
	mode      string
}

func (n *edge) stopICE() {
	if n.ice != nil {
		n.ice.cancel()
		n.ice = nil
	}
}

// Domain separation also keeps each side's ufrag unique on the host mux.
// The per-join key is issued only to the two endpoints over authenticated TLS.
func iceCredentials(key string, id byte) (string, string) {
	secret := wire.Bytes(key)
	derive := func(label string) string { return hex.EncodeToString(wire.Tag(secret, append([]byte(label), id))) }
	return derive("sc-ice-v1-ufrag"), derive("sc-ice-v1-password")
}

func (c *Client) syncICE(n *edge, p wire.Peer) {
	if c.ice.mux == nil {
		return
	}
	var endpoints [3]netip.AddrPort
	if c.ice.v4 != nil && p.ICE4 != "" {
		a, err := netip.ParseAddrPort(p.ICE4)
		if err == nil && a.Addr().Is4() && a.Port() >= 1024 {
			endpoints[0] = a
		}
	}
	if c.ice.v6 != 0 && n.v6.IsValid() && p.ICE6 >= 1024 {
		endpoints[1] = netip.AddrPortFrom(n.v6.Addr(), p.ICE6)
	}
	if c.ice.v4 != nil && p.ICELAN >= 1024 && n.lan.Addr().Is4() && n.lan.Addr().IsPrivate() {
		endpoints[2] = netip.AddrPortFrom(n.lan.Addr(), p.ICELAN)
	}
	if endpoints == [3]netip.AddrPort{} || time.Now().Before(n.iceRetry) {
		return
	}
	if n.ice != nil {
		if n.ice.conn != nil || n.ice.endpoints == endpoints {
			return
		}
		n.stopICE()
	}
	ctx, cancel := context.WithCancel(c.ctx)
	link := &iceLink{cancel: cancel, endpoints: endpoints}
	n.ice = link
	c.wg.Add(1)
	go func() {
		defer c.wg.Done()
		err := c.runICE(ctx, n, p.Slot, link)
		c.Lock()
		defer c.Unlock()
		if n.ice != link {
			return
		}
		if err != nil && ctx.Err() == nil {
			c.iceErr = "connect: " + err.Error()
		}
		n.stopICE()
		n.iceRetry = time.Now().Add(5 * time.Second)
		delete(n.paths, icePath)
		if n.active == icePath {
			n.last = time.Time{}
			n.expire(time.Now())
		}
	}()
}

func (c *Client) runICE(ctx context.Context, n *edge, id byte, link *iceLink) error {
	uf, pw := iceCredentials(n.key, c.cred.Slot)
	remoteUF, remotePW := iceCredentials(n.key, id)
	opts := []ice.AgentOption{
		ice.WithUDPMux(c.ice.mux), ice.WithLocalCredentials(uf, pw),
		ice.WithNetworkTypes([]ice.NetworkType{ice.NetworkTypeUDP4, ice.NetworkTypeUDP6}),
		ice.WithCandidateTypes([]ice.CandidateType{ice.CandidateTypeHost}),
		ice.WithMulticastDNSMode(ice.MulticastDNSModeDisabled),
	}
	if c.srv.Addr().IsLoopback() {
		opts = append(opts, ice.WithIncludeLoopback())
	}
	a, e := ice.NewAgentWithOptions(opts...)
	if e != nil {
		return e
	}
	defer a.Close()
	ready := make(chan struct{})
	if e = a.OnCandidate(func(v ice.Candidate) {
		if v == nil {
			close(ready)
		}
	}); e != nil {
		return e
	}
	if e = a.OnConnectionStateChange(func(s ice.ConnectionState) {
		if s == ice.ConnectionStateFailed {
			link.cancel()
		}
	}); e != nil {
		return e
	}
	wait, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	if e = a.GatherCandidates(); e != nil {
		return e
	}
	select {
	case <-ready:
	case <-wait.Done():
		return wait.Err()
	}
	for _, addr := range link.endpoints {
		if !addr.IsValid() {
			continue
		}
		candidate, e := ice.NewCandidateHost(&ice.CandidateHostConfig{Network: "udp", Address: addr.Addr().String(), Port: int(addr.Port()), Component: 1})
		if e != nil {
			return e
		}
		if e = a.AddRemoteCandidate(candidate); e != nil {
			return e
		}
	}
	var conn *ice.Conn
	if c.cred.Slot == 1 {
		conn, e = a.Dial(wait, remoteUF, remotePW)
	} else {
		conn, e = a.Accept(wait, remoteUF, remotePW)
	}
	if e != nil {
		return e
	}
	cancel()
	pair, e := a.GetSelectedCandidatePair()
	if e != nil {
		return e
	}
	if pair == nil {
		return errors.New("no nominated ICE pair")
	}
	c.Lock()
	if n.ice != link || ctx.Err() != nil {
		c.Unlock()
		return context.Canceled
	}
	link.conn = conn
	link.mode = "direct-ice4"
	if pair.Remote.NetworkType() == ice.NetworkTypeUDP6 {
		link.mode = "direct-ice6"
	}
	c.probe(n, id, icePath, time.Now())
	c.Unlock()
	stop := context.AfterFunc(ctx, func() { conn.SetReadDeadline(time.Now()) })
	defer stop()
	var buf [2048]byte
	for {
		l, e := conn.Read(buf[:])
		if e != nil {
			return e
		}
		if !wire.Valid(buf[:l]) || buf[5] != id {
			continue
		}
		c.Lock()
		if n.ice == link && c.peers[id] == n {
			c.onPacket(buf[:l], icePath)
		}
		c.Unlock()
	}
}
