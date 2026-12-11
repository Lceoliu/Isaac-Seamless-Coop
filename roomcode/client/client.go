// Package client is the ENet datagram carrier. There is exactly one UDP socket per endpoint.
package client

import (
	"bytes"
	"context"
	"crypto/cipher"
	"crypto/tls"
	"crypto/x509"
	_ "embed"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"sort"
	"strings"
	"sync"
	"time"
)

//go:embed service.pem
var cert []byte

const Endpoint = "106.14.141.81:3479"

type incoming struct {
	from byte
	b    []byte
}
type edge struct {
	key              string
	c                cipher.AEAD
	rx               wire.Window
	pub, lan, active netip.AddrPort
	last             time.Time
	relay, direct    uint64
	history          [2][]int64
	blocked          bool
	standby          time.Time
	verified         netip.AddrPort
	checked          time.Time
	pending          map[uint64]sent
}
type sent struct {
	at   time.Time
	addr netip.AddrPort
}
type Client struct {
	sync.Mutex
	u                 *net.UDPConn
	srv               netip.AddrPort
	http              *http.Client
	ctx               context.Context
	stop              context.CancelFunc
	cred              wire.Cred
	auth              []byte
	seq               uint64
	state             int
	reason            string
	peers             map[byte]*edge
	in                chan incoming
	wg                sync.WaitGroup
	notify            func()
	received, dropped uint64
}

func Start(code string, private bool, notify func()) (*Client, error) {
	u, e := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero})
	if e != nil {
		return nil, e
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(cert) {
		u.Close()
		return nil, errors.New("bad service certificate")
	}
	ctx, cancel := context.WithCancel(context.Background())
	c := &Client{u: u, srv: netip.MustParseAddrPort(Endpoint), http: &http.Client{Timeout: 4 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS13}}}, ctx: ctx, stop: cancel, peers: map[byte]*edge{}, in: make(chan incoming, 512), notify: notify}
	c.wg.Add(3)
	go c.read()
	go c.control(code, private)
	go c.tick()
	return c, nil
}
func (c *Client) post(ctx context.Context, path string, v, out any, k string) error {
	b, e := json.Marshal(v)
	if e != nil {
		return e
	}
	req, e := http.NewRequestWithContext(ctx, "POST", "https://"+Endpoint+"/v1/"+path, bytes.NewReader(b))
	if e != nil {
		return e
	}
	if k != "" {
		req.Header.Set("Authorization", "Bearer "+k)
	}
	r, e := c.http.Do(req)
	if e != nil {
		return e
	}
	defer r.Body.Close()
	if r.StatusCode/100 != 2 {
		v, _ := io.ReadAll(io.LimitReader(r.Body, 100))
		return fmt.Errorf("room service %d: %s", r.StatusCode, strings.TrimSpace(string(v)))
	}
	if out != nil {
		return json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(out)
	}
	return nil
}
func (c *Client) control(code string, private bool) {
	defer c.wg.Done()
	var local string
	addrs, _ := net.InterfaceAddrs()
	for _, v := range addrs {
		if a, _, e := net.ParseCIDR(v.String()); e == nil && a.To4() != nil && a.IsPrivate() {
			if private {
				break
			}
			local = net.JoinHostPort(a.String(), fmt.Sprint(c.u.LocalAddr().(*net.UDPAddr).Port))
			break
		}
	}
	var cred wire.Cred
	if e := c.post(c.ctx, "open", wire.Request{Code: code, Private: private, Local: local}, &cred, ""); e != nil {
		c.Lock()
		c.reason = e.Error()
		c.state = -1
		c.Unlock()
		return
	}
	c.Lock()
	c.cred = cred
	c.auth = wire.Bytes(cred.Key)
	c.register(make([]byte, 16))
	c.Unlock()
	for {
		var v wire.View
		e := c.post(c.ctx, "peers", credRef(cred), &v, cred.Key)
		c.Lock()
		if e == nil {
			seen := map[byte]bool{}
			for _, p := range v.Peers {
				seen[p.Slot] = true
				n := c.peers[p.Slot]
				if n == nil || n.key != p.Key {
					n = &edge{key: p.Key, c: wire.Cipher(wire.Bytes(p.Key)), pending: map[uint64]sent{}}
					c.peers[p.Slot] = n
				}
				n.pub, _ = netip.ParseAddrPort(p.Public)
				n.lan, _ = netip.ParseAddrPort(p.LAN)
			}
			for i := range c.peers {
				if !seen[i] {
					delete(c.peers, i)
				}
			}
			if cred.Slot == 1 || len(c.peers) > 0 {
				c.state = 1
			}
		}
		c.Unlock()
		select {
		case <-c.ctx.Done():
			return
		case <-time.After(time.Second):
		}
	}
}
func credRef(k wire.Cred) any {
	return struct {
		Room uint64
		Slot byte
	}{k.Room, k.Slot}
}
func (c *Client) write(b []byte, a netip.AddrPort) bool {
	n, e := c.u.WriteToUDPAddrPort(b, a)
	return e == nil && n == len(b)
}
func (c *Client) header(kind, to byte) []byte {
	c.seq++
	return wire.Prefix(kind, c.cred.Slot, to, c.cred.Room, c.seq)
}
func (c *Client) register(data []byte) {
	c.write(wire.Sign(c.auth, append(c.header(wire.Register, 0), data...)), c.srv)
}
func (c *Client) emit(n *edge, kind, id byte, data []byte, dest netip.AddrPort) bool {
	inner := wire.Seal(n.c, c.header(kind, id), data)
	if dest.IsValid() {
		if n.blocked {
			return true
		}
		return c.write(inner, dest)
	}
	return c.write(wire.Sign(c.auth, append(c.header(wire.Relay, id), inner...)), c.srv)
}
func (c *Client) tick() {
	defer c.wg.Done()
	t := time.NewTicker(250 * time.Millisecond)
	defer t.Stop()
	var reg time.Time
	for {
		select {
		case <-c.ctx.Done():
			return
		case now := <-t.C:
			c.Lock()
			if c.auth != nil {
				if now.Sub(reg) > 8*time.Second {
					c.register(make([]byte, 16))
					reg = now
				}
				for id, n := range c.peers {
					if n.active.IsValid() && now.Sub(n.last) > 1500*time.Millisecond {
						n.active = netip.AddrPort{}
					}
					for k, p := range n.pending {
						if now.Sub(p.at) > 3*time.Second {
							delete(n.pending, k)
						}
					}
					targets := []netip.AddrPort{}
					if !n.active.IsValid() || now.Sub(n.standby) > 2*time.Second {
						targets = append(targets, netip.AddrPort{})
						n.standby = now
					}
					if !n.blocked {
						if n.active.IsValid() {
							targets = append(targets, n.active)
						} else {
							if n.pub.IsValid() {
								targets = append(targets, n.pub)
							}
							if n.lan.IsValid() && n.lan != n.pub {
								targets = append(targets, n.lan)
							}
						}
					}
					for _, a := range targets {
						var stamp [8]byte
						token := c.seq + 1
						binary.BigEndian.PutUint64(stamp[:], token)
						n.pending[token] = sent{now, a}
						c.emit(n, wire.Probe, id, stamp[:], a)
					}
				}
			}
			c.Unlock()
		}
	}
}
func (c *Client) read() {
	defer c.wg.Done()
	var buf [wire.Max + 1]byte
	for {
		l, addr, e := c.u.ReadFromUDPAddrPort(buf[:])
		if e != nil {
			return
		}
		b := buf[:l]
		if !wire.Valid(b) {
			continue
		}
		c.Lock()
		c.onPacket(b, addr)
		c.Unlock()
	}
}
func (c *Client) onPacket(b []byte, a netip.AddrPort) {
	if c.auth == nil || wire.Number(b[8:]) != c.cred.Room || b[6] != c.cred.Slot {
		return
	}
	via := a == c.srv
	if via && b[4] == wire.Challenge {
		if wire.Verify(c.auth, b) && len(b) == wire.Header+32 {
			c.register(b[wire.Header : wire.Header+16])
		}
		return
	}
	src := b[5]
	n := c.peers[src]
	if n == nil || (!via && (n.blocked || !n.pub.IsValid())) {
		return
	}
	data, e := wire.Open(n.c, b)
	if e != nil || !n.rx.Accept(wire.Number(b[16:])) {
		return
	}
	switch b[4] {
	case wire.Probe:
		if len(data) == 8 {
			target := a
			if via {
				target = netip.AddrPort{}
			}
			c.emit(n, wire.Pong, src, data, target)
			// A verified check can reveal the peer-reflexive address. Verify the return path before using it.
			if !via && a != n.pub && a != n.lan && !n.active.IsValid() {
				n.pub = a
			}
		}
	case wire.Pong:
		if len(data) != 8 {
			return
		}
		k := wire.Number(data)
		p, ok := n.pending[k]
		if !ok || via == p.addr.IsValid() || (!via && a != p.addr) {
			return
		}
		delete(n.pending, k)
		i := 0
		if !via {
			i = 1
			if n.active == a {
				n.last = time.Now()
			} else if !n.active.IsValid() {
				n.verified = a
				n.checked = time.Now()
				if c.cred.Slot == 1 {
					c.emit(n, wire.Nominate, src, nil, a)
				}
			}
		}
		h := append(n.history[i], time.Since(p.at).Microseconds())
		if len(h) > 120 {
			h = h[1:]
		}
		n.history[i] = h
	case wire.Nominate:
		if !via && src == 1 && (n.active == a || (n.verified == a && time.Since(n.checked) < time.Second)) {
			n.active = a
			n.last = time.Now()
			c.emit(n, wire.Confirm, src, nil, a)
		}
	case wire.Confirm:
		if !via && c.cred.Slot == 1 && n.verified == a && time.Since(n.checked) < time.Second {
			n.active = a
			n.last = time.Now()
		}
	case wire.Data:
		if len(data) == 0 || len(data) > 1200 {
			return
		}
		if via {
			n.relay++
		} else {
			n.direct++
		}
		select {
		case c.in <- incoming{src, data}:
			c.received++
			if c.notify != nil {
				c.notify()
			}
		default:
			c.dropped++
		}
	}
}
func (c *Client) Send(id byte, b []byte) bool {
	c.Lock()
	defer c.Unlock()
	n := c.peers[id]
	return n != nil && len(b) <= 1200 && c.emit(n, wire.Data, id, b, n.active)
}
func (c *Client) Read(out []byte) (byte, int) {
	select {
	case m := <-c.in:
		if len(m.b) > len(out) {
			return 0, -2
		}
		return m.from, copy(out, m.b)
	default:
		return 0, 0
	}
}
func (c *Client) Status() (int, string, string, byte) {
	c.Lock()
	defer c.Unlock()
	return c.state, c.reason, c.cred.Code, c.cred.Slot
}
func (c *Client) Block(id byte, block bool) {
	c.Lock()
	defer c.Unlock()
	if n := c.peers[id]; n != nil {
		n.blocked = block /* simulated direct packet loss: keep the selected path until its normal timeout */
	}
}

type Measure struct {
	Mode                                             string
	DirectRX, RelayRX                                uint64
	DirectP50us, DirectP95us, RelayP50us, RelayP95us int64
	DirectN, RelayN                                  int
}

func pct(v []int64, p int) int64 {
	if len(v) == 0 {
		return -1
	}
	w := append([]int64(nil), v...)
	sort.Slice(w, func(i, j int) bool { return w[i] < w[j] })
	return w[(p*len(w)+99)/100-1]
}
func (c *Client) Stats() map[byte]Measure {
	c.Lock()
	defer c.Unlock()
	m := map[byte]Measure{}
	for i, n := range c.peers {
		mode := "relay"
		if n.active.IsValid() {
			mode = "direct-public"
			if n.active == n.lan {
				mode = "direct-lan"
			}
		}
		m[i] = Measure{mode, n.direct, n.relay, pct(n.history[1], 50), pct(n.history[1], 95), pct(n.history[0], 50), pct(n.history[0], 95), len(n.history[1]), len(n.history[0])}
	}
	return m
}
func (c *Client) Close() {
	c.stop()
	c.u.Close()
	c.wg.Wait()
	cred := c.cred
	if cred.Key != "" {
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			c.post(ctx, "leave", credRef(cred), nil, cred.Key)
			c.http.CloseIdleConnections()
		}()
	} else {
		c.http.CloseIdleConnections()
	}
}
