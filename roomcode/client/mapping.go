package client

import (
	"context"
	"net"
	"net/netip"
	"time"

	natpmp "github.com/jackpal/go-nat-pmp"
	"seamlesscoop/roomcode/wire"
)

// Do not advertise an unrelated tunnel or a link-local IPv6 address.
func localV6(local netip.AddrPort) *net.UDPConn {
	if local.Addr().IsLoopback() {
		return nil
	}
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	for _, nic := range ifaces {
		if nic.Flags&net.FlagUp == 0 || nic.Flags&net.FlagLoopback != 0 {
			continue
		}
		addresses, err := nic.Addrs()
		if err != nil {
			continue
		}
		owns := false
		var v6 netip.AddrPort
		for _, item := range addresses {
			prefix, err := netip.ParsePrefix(item.String())
			if err != nil {
				continue
			}
			a := prefix.Addr().Unmap()
			if a == local.Addr() {
				owns = true
			}
			if a.Is6() {
				if cand := wire.IPv6Candidate(netip.AddrPortFrom(a, local.Port()).String()); cand.IsValid() {
					v6 = cand
				}
			}
		}
		if owns && v6.IsValid() {
			u, err := net.ListenUDP("udp6", net.UDPAddrFromAddrPort(v6))
			if err == nil {
				return u
			}
		}
	}
	return nil
}

const leaseSeconds = 120

type lease struct {
	address  netip.AddrPort
	lifetime time.Duration
	protocol string
	renew    func() (netip.AddrPort, time.Duration, error)
	release  func() error
}

type pmpAPI interface {
	GetExternalAddress() (*natpmp.GetExternalAddressResult, error)
	AddPortMapping(string, int, int, int) (*natpmp.AddPortMappingResult, error)
}

func pmpLease(p pmpAPI, port uint16) (*lease, error) {
	external := int(port)
	l := &lease{protocol: "nat-pmp"}
	l.renew = func() (netip.AddrPort, time.Duration, error) {
		addr, err := p.GetExternalAddress()
		if err != nil {
			return netip.AddrPort{}, 0, err
		}
		a := netip.AddrFrom4(addr.ExternalIPAddress)
		if !a.IsGlobalUnicast() {
			return netip.AddrPort{}, 0, errNoGateway
		}
		v, err := p.AddPortMapping("udp", int(port), external, leaseSeconds)
		if err != nil {
			return netip.AddrPort{}, 0, err
		}
		if v.InternalPort != port || v.MappedExternalPort < 1024 || v.PortMappingLifetimeInSeconds == 0 {
			return netip.AddrPort{}, 0, errNoGateway
		}
		external = int(v.MappedExternalPort)
		return netip.AddrPortFrom(a, v.MappedExternalPort), time.Duration(v.PortMappingLifetimeInSeconds) * time.Second, nil
	}
	l.release = func() error { _, err := p.AddPortMapping("udp", int(port), 0, 0); return err }
	var err error
	l.address, l.lifetime, err = l.renew()
	return l, err
}

func acquire(ctx context.Context, local netip.AddrPort, gw netip.Addr) (*lease, error) {
	p := natpmp.NewClientWithLocalAndTimeout(gw.AsSlice(), local.Addr().AsSlice(), 600*time.Millisecond)
	l, err := pmpLease(p, local.Port())
	if err == nil || ctx.Err() != nil {
		return l, err
	}
	return upnpLease(ctx, local, gw)
}

// Run gateway I/O off the game and signaling loops. Ordinary working paths
// need no lease. Renew only while the room still has capable peers.
func (c *Client) mapGateway(local netip.AddrPort) {
	gw := defaultGateway(local.Addr())
	if !wire.InsideNAT(gw) {
		c.setMapping(netip.AddrPort{}, "no-gateway")
		return
	}
	var l *lease
	defer func() {
		if l != nil {
			c.dropLease(l)
		}
	}()
	timer := time.NewTimer(0)
	defer timer.Stop()
	var renew, retry time.Time
	for {
		select {
		case <-c.ctx.Done():
			return
		case now := <-timer.C:
			c.Lock()
			present, needed := false, false
			for _, p := range c.peers {
				if p.auto {
					present = true
					needed = needed || !p.active.IsValid()
				}
			}
			c.Unlock()
			switch {
			case l != nil && !present:
				c.dropLease(l)
				l = nil
			case l != nil && !now.Before(renew):
				a, t, err := l.renew()
				if err != nil {
					c.dropLease(l)
					l = nil
					retry = now.Add(5 * time.Second)
				} else {
					renew = now.Add(t / 2)
					c.setMapping(a, l.protocol)
				}
			case l == nil && needed && !now.Before(retry):
				v, err := acquire(c.ctx, local, gw)
				if err != nil {
					c.setMapping(netip.AddrPort{}, "unavailable")
					retry = now.Add(30 * time.Second)
				} else {
					l = v
					c.setMapping(l.address, l.protocol)
					renew = now.Add(l.lifetime / 2)
				}
			}
			timer.Reset(time.Second)
		}
	}
}
func (c *Client) setMapping(addr netip.AddrPort, protocol string) {
	c.Lock()
	c.mapped, c.mapping = addr, protocol
	c.Unlock()
}
func (c *Client) dropLease(l *lease) {
	c.setMapping(netip.AddrPort{}, "")
	if err := l.release(); err != nil {
		c.setMapping(netip.AddrPort{}, "lease-expiring")
	}
}
