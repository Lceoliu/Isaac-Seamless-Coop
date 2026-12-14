package client

import (
	"context"
	"net/netip"
	"net/url"
	"testing"
	"time"

	"github.com/huin/goupnp/soap"
	natpmp "github.com/jackpal/go-nat-pmp"
)

type mockPMP struct{ calls [][3]int }

func (*mockPMP) GetExternalAddress() (*natpmp.GetExternalAddressResult, error) {
	return &natpmp.GetExternalAddressResult{ExternalIPAddress: [4]byte{10, 19, 73, 180}}, nil
}
func (p *mockPMP) AddPortMapping(kind string, inner, outer, life int) (*natpmp.AddPortMappingResult, error) {
	if kind != "udp" {
		return nil, errNoGateway
	}
	p.calls = append(p.calls, [3]int{inner, outer, life})
	return &natpmp.AddPortMappingResult{InternalPort: uint16(inner), MappedExternalPort: 45678, PortMappingLifetimeInSeconds: 90}, nil
}
func TestPMPUsesReturnedPort(t *testing.T) {
	p := new(mockPMP)
	l, err := pmpLease(p, 49000)
	if err != nil || l.address.String() != "10.19.73.180:45678" || l.lifetime != 90*time.Second {
		t.Fatal(l, err)
	}
	if _, _, err = l.renew(); err != nil {
		t.Fatal(err)
	}
	if err = l.release(); err != nil {
		t.Fatal(err)
	}
	if len(p.calls) != 3 || p.calls[0] != [3]int{49000, 49000, 120} || p.calls[1] != [3]int{49000, 45678, 120} || p.calls[2] != [3]int{49000, 0, 0} {
		t.Fatal(p.calls)
	}
}

type mockIGD struct {
	label         string
	adds, deletes int
}

func (*mockIGD) GetExternalIPAddressCtx(context.Context) (string, error) { return "100.66.1.8", nil }
func (d *mockIGD) GetSpecificPortMappingEntryCtx(context.Context, string, uint16, string) (uint16, string, bool, string, uint32, error) {
	if d.label == "" {
		f := new(soap.SOAPFaultError)
		f.Detail.UPnPError.Errorcode = 714
		return 0, "", false, "", 0, f
	}
	return 48480, "192.168.1.50", true, d.label, 120, nil
}
func (d *mockIGD) AddPortMappingCtx(_ context.Context, _ string, outer uint16, proto string, port uint16, host string, enabled bool, label string, life uint32) error {
	if port != 48480 || port != outer || proto != "UDP" || life != 120 || host != "192.168.1.50" || !enabled {
		return errNoGateway
	}
	d.label = label
	d.adds++
	return nil
}
func (d *mockIGD) DeletePortMappingCtx(_ context.Context, _ string, port uint16, proto string) error {
	if port != 48480 || proto != "UDP" {
		return errNoGateway
	}
	d.deletes++
	d.label = ""
	return nil
}
func TestIGDOnlyReleasesOwnLease(t *testing.T) {
	d := new(mockIGD)
	local := netip.MustParseAddrPort("192.168.1.50:48480")
	l, err := mapIGD(context.Background(), d, local)
	if err != nil || l.address.String() != "100.66.1.8:48480" {
		t.Fatal(l, err)
	}
	if _, _, err = l.renew(); err != nil {
		t.Fatal(err)
	}
	if err = l.release(); err != nil || d.adds != 2 || d.deletes != 1 {
		t.Fatal(d, err)
	}
	d.label = "another session"
	if _, err = mapIGD(context.Background(), d, local); err == nil {
		t.Fatal("overwrote another rule")
	}
	if l.release() == nil || d.deletes != 1 || d.adds != 2 {
		t.Fatal("deleted a foreign rule")
	}
}
func TestGatewayURLScope(t *testing.T) {
	gw := netip.MustParseAddr("192.168.1.1")
	for _, raw := range []string{"http://192.168.1.1:5000/igd", "http://localhost/", "http://192.168.1.1@192.168.1.2/", "http://192.168.1.1.example.com/"} {
		u, err := url.Parse(raw)
		if err != nil || gatewayURL(u, gw) != (u.Port() == "5000") {
			t.Fatal(raw, err)
		}
	}
}
