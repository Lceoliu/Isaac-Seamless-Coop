package client

import (
	"bufio"
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"time"

	"github.com/huin/goupnp"
	igd "github.com/huin/goupnp/dcps/internetgateway2"
	"github.com/huin/goupnp/soap"
	"seamlesscoop/roomcode/wire"
)

var errNoGateway = errors.New("no usable UDP lease on the routed gateway")

type igdService interface {
	GetExternalIPAddressCtx(context.Context) (string, error)
	AddPortMappingCtx(context.Context, string, uint16, string, uint16, string, bool, string, uint32) error
	GetSpecificPortMappingEntryCtx(context.Context, string, uint16, string) (uint16, string, bool, string, uint32, error)
	DeletePortMappingCtx(context.Context, string, uint16, string) error
}

func gatewayURL(u *url.URL, gw netip.Addr) bool {
	return u != nil && u.Scheme == "http" && u.User == nil && u.Hostname() == gw.String()
}

// Accept only the selected gateway. Never fetch an SSDP URL or send a SOAP
// request to a different device, a hostname, a proxy or a redirect target.
func discoverGateway(local, gw netip.Addr) (*url.URL, error) {
	u, err := net.ListenUDP("udp4", &net.UDPAddr{IP: local.AsSlice()})
	if err != nil {
		return nil, err
	}
	defer u.Close()
	if err = u.SetDeadline(time.Now().Add(1200 * time.Millisecond)); err != nil {
		return nil, err
	}
	// Some IGDs listen only for standard link-local SSDP discovery.
	for _, dst := range []netip.Addr{gw, netip.MustParseAddr("239.255.255.250")} {
		msg := fmt.Sprintf("M-SEARCH * HTTP/1.1\r\nHOST: %s:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n", dst)
		if _, err = u.WriteToUDPAddrPort([]byte(msg), netip.AddrPortFrom(dst, 1900)); err != nil && dst == gw {
			return nil, err
		}
	}
	var b [4096]byte
	var n int
	for {
		var from netip.AddrPort
		n, from, err = u.ReadFromUDPAddrPort(b[:])
		if err != nil {
			return nil, err
		}
		if from.Addr() == gw {
			break
		}
	}
	res, err := http.ReadResponse(bufio.NewReader(bytes.NewReader(b[:n])), nil)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	loc, err := url.Parse(res.Header.Get("Location"))
	if err != nil || res.StatusCode != http.StatusOK || !gatewayURL(loc, gw) {
		return nil, errNoGateway
	}
	return loc, nil
}

func igdClient(ctx context.Context, loc *url.URL, gw netip.Addr) (igdService, error) {
	if !gatewayURL(loc, gw) {
		return nil, errNoGateway
	}
	h := http.Client{Transport: &http.Transport{DisableKeepAlives: true}, Timeout: time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, "GET", loc.String(), nil)
	if err != nil {
		return nil, err
	}
	res, err := h.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, errNoGateway
	}
	var root goupnp.RootDevice
	if err = xml.NewDecoder(io.LimitReader(res.Body, 256<<10)).Decode(&root); err != nil {
		return nil, err
	}
	base := loc
	if root.URLBaseStr != "" {
		base, err = url.Parse(root.URLBaseStr)
		if err != nil || !gatewayURL(base, gw) {
			return nil, errNoGateway
		}
	}
	root.SetURLBase(base)
	for _, kind := range []string{"WANIPConnection:2", "WANIPConnection:1", "WANPPPConnection:1"} {
		for _, service := range root.Device.FindService("urn:schemas-upnp-org:service:" + kind) {
			sc := service.NewSOAPClient()
			if !gatewayURL(&sc.EndpointURL, gw) {
				continue
			}
			sc.HTTPClient = h
			s := goupnp.ServiceClient{SOAPClient: sc, Service: service, RootDevice: &root, Location: loc}
			switch kind {
			case "WANIPConnection:2":
				return &igd.WANIPConnection2{ServiceClient: s}, nil
			case "WANIPConnection:1":
				return &igd.WANIPConnection1{ServiceClient: s}, nil
			case "WANPPPConnection:1":
				return &igd.WANPPPConnection1{ServiceClient: s}, nil
			}
		}
	}
	return nil, errNoGateway
}

func upnpLease(ctx context.Context, local netip.AddrPort, gw netip.Addr) (*lease, error) {
	loc, err := discoverGateway(local.Addr(), gw)
	if err != nil {
		return nil, err
	}
	client, err := igdClient(ctx, loc, gw)
	if err != nil {
		return nil, err
	}
	return mapIGD(ctx, client, local)
}

func mapIGD(ctx context.Context, client igdService, local netip.AddrPort) (*lease, error) {
	port := local.Port()
	l := &lease{protocol: "upnp"}
	label := fmt.Sprintf("Seamless Coop %x", wire.Random(4))
	// A conflicting or replaced rule belongs to someone else. Never
	// overwrite it, including on renewal, or delete it on leave.
	owned := func(ctx context.Context) (bool, error) {
		inner, ip, _, tag, _, err := client.GetSpecificPortMappingEntryCtx(ctx, "", port, "UDP")
		if err != nil {
			var fault *soap.SOAPFaultError
			if errors.As(err, &fault) && fault.Detail.UPnPError.Errorcode == 714 {
				return false, nil
			}
			return false, err
		}
		if tag != label || inner != port || ip != local.Addr().String() {
			return false, errNoGateway
		}
		return true, nil
	}
	l.renew = func() (netip.AddrPort, time.Duration, error) {
		ip, err := client.GetExternalIPAddressCtx(ctx)
		if err != nil {
			return netip.AddrPort{}, 0, err
		}
		addr, err := netip.ParseAddr(ip)
		if err != nil || !addr.Is4() || !addr.IsGlobalUnicast() {
			return netip.AddrPort{}, 0, errNoGateway
		}
		if _, err = owned(ctx); err != nil {
			return netip.AddrPort{}, 0, err
		}
		// No lifetime=0 fallback: some devices only accept permanent rules.
		if err = client.AddPortMappingCtx(ctx, "", port, "UDP", port, local.Addr().String(), true, label, leaseSeconds); err != nil {
			return netip.AddrPort{}, 0, err
		}
		return netip.AddrPortFrom(addr, port), leaseSeconds * time.Second, nil
	}
	l.release = func() error {
		end, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		if ok, err := owned(end); !ok {
			return err
		}
		return client.DeletePortMappingCtx(end, "", port, "UDP")
	}
	var err error
	l.address, l.lifetime, err = l.renew()
	return l, err
}
