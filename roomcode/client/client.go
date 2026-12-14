// Package client is the ENet datagram carrier. One game socket per address family.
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
	"slices"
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
	ice                          *iceLink
	iceRetry                     time.Time
	relay                        relayPath
	mode                         string
	key                          string
	c                            cipher.AEAD
	rx                           wire.Window
	pub, lan, active             netip.AddrPort
	mapped, v6, learned          netip.AddrPort
	learnedAt, started           time.Time
	auto                         bool
	last                         time.Time
	direct                       uint64
	paths                        map[netip.AddrPort]*pathRTT
	nextCheck, switched, offerAt time.Time
	offer                        netip.AddrPort
	offerSeq, lastNomination     uint64
	committing                   bool
	blocked                      bool

	nominated   netip.AddrPort
	nominatedAt time.Time
	pending     map[uint64]sent
}
type sent struct {
	at   time.Time
	addr netip.AddrPort
}
type Client struct {
	ice    icePool
	iceErr string
	sync.Mutex
	u                 *net.UDPConn
	u6                *net.UDPConn
	mapped            netip.AddrPort
	mapping           string
	stream            *wire.Stream
	stopStream        context.CancelFunc
	retryStream       time.Time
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
	if private {
		return nil, errors.New("private relay unavailable; use a Steam friends room")
	}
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
	go c.control(code)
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
		return json.NewDecoder(io.LimitReader(r.Body, 8192)).Decode(out)
	}
	return nil
}

// Ask the OS for the source address it routes to the rendezvous service.
// The lookup socket never sends a datagram. Advertise the game socket's port.
func (c *Client) localEndpoint() (netip.AddrPort, error) {
	route, err := net.DialUDP("udp4", nil, net.UDPAddrFromAddrPort(c.srv))
	if err != nil {
		return netip.AddrPort{}, err
	}
	defer route.Close()
	ip := route.LocalAddr().(*net.UDPAddr).AddrPort().Addr().Unmap()
	return netip.AddrPortFrom(ip, c.u.LocalAddr().(*net.UDPAddr).AddrPort().Port()), nil
}

func (c *Client) control(code string) {
	defer c.wg.Done()
	endpoint, err := c.localEndpoint()
	if err != nil {
		c.Lock()
		c.reason, c.state = err.Error(), -1
		c.Unlock()
		return
	}
	var local string
	if endpoint.Addr().IsPrivate() {
		local = endpoint.String()
	}
	var cred wire.Cred
	req := wire.Request{Code: code, Fallback: true, Local: local}
	e := c.post(c.ctx, "open", req, &cred, "")
	if e != nil && strings.Contains(e.Error(), "409: Direct-only service") {
		// Older room services cannot negotiate relay. Retry once with
		// the original direct-only contract, never with a legacy relay mode.
		req.Fallback, req.DirectOnly = false, true
		e = c.post(c.ctx, "open", req, &cred, "")
	}
	if e != nil {
		c.Lock()
		c.reason = e.Error()
		c.state = -1
		c.Unlock()
		return
	}
	v6 := localV6(endpoint)
	if v6 != nil {
		c.wg.Add(1)
		go c.readSocket(v6)
	}
	c.Lock()
	if c.ctx.Err() != nil {
		if v6 != nil {
			v6.Close()
		}
		c.Unlock()
		return
	}
	c.u6 = v6
	c.cred = cred
	c.auth = wire.Bytes(cred.Key)
	c.register(make([]byte, 16))
	if cred.ICE {
		c.openICE(endpoint.Addr())
		if c.ice.v4 != nil {
			c.ice.v4.register(make([]byte, 16))
		}
	}
	c.Unlock()
	joinDeadline := time.Now().Add(12 * time.Second)
	poll := wire.Poll{Room: cred.Room, Slot: cred.Slot, Auto: true, ICE: c.ice.mux != nil, ICE6: c.ice.v6}
	if c.ice.v4 != nil && endpoint.Addr().IsPrivate() {
		poll.ICELAN = c.ice.v4.LocalAddr().(*net.UDPAddr).AddrPort().Port()
	}
	if v6 != nil {
		poll.IPv6 = v6.LocalAddr().String()
	}
	var mappingStarted bool
	for {
		c.Lock()
		poll.Streams = 0
		for id, n := range c.peers {
			if n.relay.wantStream {
				poll.Streams |= 1 << id
			}
		}
		poll.Mapped = ""
		if c.mapped.IsValid() {
			poll.Mapped = c.mapped.String()
		}
		c.Unlock()
		var v wire.View
		e := c.post(c.ctx, "peers", poll, &v, cred.Key)
		c.Lock()
		if e == nil {
			seen := map[byte]bool{}
			for _, p := range v.Peers {
				seen[p.Slot] = true
				n := c.peers[p.Slot]
				if n == nil || n.key != p.Key {
					if n != nil {
						n.stopICE()
					}
					n = &edge{started: time.Now(), key: p.Key, c: wire.Cipher(wire.Bytes(p.Key)), pending: map[uint64]sent{}}
					c.peers[p.Slot] = n
				}
				n.pub, _ = netip.ParseAddrPort(p.Public)
				n.lan, _ = netip.ParseAddrPort(p.LAN)
				n.mapped, _ = netip.ParseAddrPort(p.Mapped)
				n.v6 = wire.IPv6Candidate(p.IPv6)
				n.auto = p.Auto
				c.syncICE(n, p)
				allowed := cred.Fallback && p.Fallback
				if n.relay.allowed != allowed || n.relay.stream != p.Stream {
					n.relay.allowed = allowed
					n.relay.stream = p.Stream
					n.relay.ack = time.Time{}
					n.relay.began = time.Time{}
				}
				if n.auto && !mappingStarted && !n.active.IsValid() && time.Since(n.started) >= time.Second && wire.InsideNAT(endpoint.Addr()) {
					mappingStarted = true
					go c.mapGateway(endpoint)
				}
			}
			for i := range c.peers {
				if !seen[i] {
					c.peers[i].stopICE()
					delete(c.peers, i)
				}
			}
			if cred.Slot == 1 {
				c.state = 1
			}
		}
		if cred.Slot != 1 && c.state == 0 && time.Now().After(joinDeadline) {
			c.state, c.reason = -1, "UDP direct connection failed; use a Steam friends room"
			if n := c.peers[1]; n != nil && n.relay.allowed {
				c.reason = "Direct and relay connections failed"
			}
			c.Unlock()
			return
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
	u := c.u
	if a.Addr().Is6() {
		u = c.u6
		if u == nil {
			return false
		}
	}
	n, e := u.WriteToUDPAddrPort(b, a)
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
	if !dest.IsValid() || dest == c.srv {
		return false
	}
	if n.blocked {
		return true
	} // controlled direct-path loss
	if dest == icePath {
		if n.ice == nil || n.ice.conn == nil {
			return false
		}
		b := wire.Seal(n.c, c.header(kind, id), data)
		count, err := n.ice.conn.Write(b)
		if err != nil {
			c.iceErr = "write: " + err.Error()
		}
		return err == nil && count == len(b)
	}
	return c.write(wire.Seal(n.c, c.header(kind, id), data), dest)
}

// A triggered check uses the same socket and authentication as the
// periodic probes. Keep the reflected endpoint separate from /peers.
func (c *Client) probe(n *edge, id byte, a netip.AddrPort, now time.Time) {
	var stamp [8]byte
	token := c.seq + 1
	binary.BigEndian.PutUint64(stamp[:], token)
	if c.emit(n, wire.Probe, id, stamp[:], a) {
		n.pending[token] = sent{now, a}
	}
}
func (c *Client) learn(n *edge, id byte, a netip.AddrPort) {
	if a == icePath || n.active.IsValid() || a == n.learned || a == n.pub || a == n.lan || a == n.mapped || a == n.v6 {
		return
	}
	n.learned, n.learnedAt = a, time.Now()
	c.probe(n, id, a, n.learnedAt)
}

// Each address has independent RTT samples. The active path keeps the public
// statistics window; alternatives only need three consecutive observations.
type pathRTT struct {
	last    time.Time
	samples []int64
}

func (n *edge) record(a netip.AddrPort, now time.Time, us int64) {
	if n.paths == nil {
		n.paths = make(map[netip.AddrPort]*pathRTT)
	}
	p := n.paths[a]
	if p == nil || now.Sub(p.last) > 1500*time.Millisecond {
		p = &pathRTT{}
		n.paths[a] = p
	}
	p.last = now
	limit := 3
	if n.active == a {
		limit = 120
	}
	if len(p.samples) == limit {
		copy(p.samples, p.samples[1:])
		p.samples = p.samples[:limit-1]
	}
	p.samples = append(p.samples, us)
}

func (n *edge) fresh(a netip.AddrPort, now time.Time) bool {
	p := n.paths[a]
	return p != nil && now.Sub(p.last) < time.Second
}

// Compare with the recent active median, not a single delayed frame.
// Do not trade a stable path for a marginal or transient improvement.
func (n *edge) better(a netip.AddrPort, now time.Time) bool {
	if a == n.active || !n.fresh(n.active, now) || !n.fresh(a, now) || now.Sub(n.switched) < 3*time.Second {
		return false
	}
	base, alt := n.paths[n.active].samples, n.paths[a].samples
	if len(base) < 4 || len(alt) < 3 {
		return false
	}
	m := pct(base[max(0, len(base)-8):], 50)
	return slices.Max(alt) < m-max(int64(10000), m/5)
}

func (n *edge) expire(now time.Time) {
	if n.active.IsValid() && now.Sub(n.last) > 1500*time.Millisecond {
		n.active = netip.AddrPort{}
		n.nominated = netip.AddrPort{}
		n.nominatedAt = time.Time{}
		n.offer = netip.AddrPort{}
		n.committing = false
		clear(n.paths)
		clear(n.pending)
	}
	for a, p := range n.paths {
		if now.Sub(p.last) > 1500*time.Millisecond {
			delete(n.paths, a)
		}
	}
}

func (c *Client) pong(n *edge, id byte, a netip.AddrPort, probe sent) {
	now := time.Now()
	n.record(a, now, now.Sub(probe.at).Microseconds())
	if a == n.active {
		n.last = now
		if n.committing {
			c.emit(n, wire.Nominate, id, nil, a)
		}
		return
	}
	if c.cred.Slot != 1 {
		return
	}
	if !n.active.IsValid() {
		if n.nominated == a || now.Sub(n.nominatedAt) >= 750*time.Millisecond {
			if n.nominated != a {
				n.nominated, n.nominatedAt = a, now
			}
			c.emit(n, wire.Nominate, id, nil, a)
		}
		return
	}
	// Offer only after both paths have samples. A legacy peer ignores this
	// optional direct-only message; no game traffic changes until PathReady.
	if n.committing || now.Sub(n.offerAt) < time.Second || !n.better(a, now) {
		return
	}
	n.offer, n.offerAt, n.offerSeq = a, now, c.seq+1
	c.emit(n, wire.PathOffer, id, nil, a)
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
					if c.ice.v4 != nil {
						c.ice.v4.register(make([]byte, 16))
					}
					reg = now
				}
				needStream := false
				for id, n := range c.peers {
					n.expire(now)
					for k, p := range n.pending {
						if now.Sub(p.at) > 3*time.Second {
							delete(n.pending, k)
						}
					}
					if c.probeRelay(n, id, now) {
						needStream = true
					}
					if n.blocked {
						continue
					}
					if n.active.IsValid() {
						c.probe(n, id, n.active, now)
						if now.Before(n.nextCheck) {
							continue
						}
						n.nextCheck = now.Add(750 * time.Millisecond)
					}
					if now.Sub(n.learnedAt) > 4*time.Second {
						n.learned = netip.AddrPort{}
					}
					if n.ice != nil && n.ice.conn != nil && n.active != icePath {
						c.probe(n, id, icePath, now)
					}
					candidates := [...]netip.AddrPort{n.lan, n.mapped, n.v6, n.learned, n.pub}
					for i, a := range candidates {
						if a.IsValid() && a != n.active && !slices.Contains(candidates[:i], a) {
							c.probe(n, id, a, now)
						}
					}
				}
				c.manageStream(needStream, now)
			}
			c.Unlock()
		}
	}
}
func (c *Client) read() { c.readSocket(c.u) }
func (c *Client) readSocket(u *net.UDPConn) {
	defer c.wg.Done()
	var buf [wire.Max + 1]byte
	for {
		l, addr, e := u.ReadFromUDPAddrPort(buf[:])
		if e != nil {
			if errors.Is(e, net.ErrClosed) || c.ctx.Err() != nil {
				return
			}
			// Unreachable candidates can produce per-datagram ICMP errors.
			continue
		}
		b := buf[:l]
		if !wire.Valid(b) || addr.Addr().Is4In6() {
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
	if via && wire.IsRelay(b) {
		c.receiveRelay(b, false)
		return
	}
	if via && b[4] == wire.Challenge {
		if wire.Verify(c.auth, b) && len(b) == wire.Header+32 {
			c.register(b[wire.Header : wire.Header+16])
		}
		return
	}
	src := b[5]
	n := c.peers[src]
	if via || n == nil || n.blocked || (!n.pub.IsValid() && !n.relay.allowed) {
		return
	}
	data, e := wire.Open(n.c, b)
	if e != nil || !n.rx.Accept(wire.Number(b[16:])) {
		return
	}
	switch b[4] {
	case wire.Probe:
		if len(data) == 8 {
			c.emit(n, wire.Pong, src, data, a)
			c.learn(n, src, a)
		}
	case wire.Pong:
		if len(data) != 8 {
			return
		}
		k := wire.Number(data)
		p, ok := n.pending[k]
		if !ok || time.Since(p.at) > 3*time.Second {
			return
		}
		if a != p.addr {
			c.learn(n, src, a)
			return
		}
		delete(n.pending, k)
		c.pong(n, src, a, p)
	case wire.PathOffer:
		if src == 1 && n.active.IsValid() && a != n.active && n.fresh(a, time.Now()) {
			c.emit(n, wire.PathReady, src, b[16:24], a)
		}
	case wire.PathReady:
		now := time.Now()
		if c.cred.Slot == 1 && a == n.offer && len(data) == 8 && wire.Number(data) == n.offerSeq &&
			now.Sub(n.offerAt) < time.Second && n.better(a, now) {
			n.activate(a)
			n.committing = true
			n.nominated = a
			c.emit(n, wire.Nominate, src, nil, a)
		}
	case wire.Nominate:
		seq := wire.Number(b[16:])
		if src == 1 && seq > n.lastNomination && (n.active == a || n.fresh(a, time.Now())) {
			n.lastNomination = seq
			n.activate(a)
			if c.state == 0 {
				c.state = 1
			}
			c.emit(n, wire.Confirm, src, nil, a)
		}
	case wire.Confirm:
		if c.cred.Slot == 1 && a == n.nominated && n.fresh(a, time.Now()) {
			n.activate(a)
			n.committing = false
		}
	case wire.Data:
		if a != n.active || len(data) == 0 || len(data) > 1200 {
			return
		}
		n.direct++
		c.deliver(src, data)
	}
}
func (c *Client) deliver(src byte, data []byte) {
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
func (c *Client) Send(id byte, b []byte) bool {
	c.Lock()
	defer c.Unlock()
	n := c.peers[id]
	if n == nil || len(b) == 0 || len(b) > 1200 {
		return false
	}
	if n.active.IsValid() {
		return c.emit(n, wire.Data, id, b, n.active)
	}
	return n.relay.ready(time.Now()) && c.sendRelay(n, id, wire.RelayData, b)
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
	Mode                     string
	Mapping                  string
	DirectRX, RelayRX        uint64
	DirectP50us, DirectP95us int64
	DirectN                  int
}

func pct(v []int64, p int) int64 {
	if len(v) == 0 {
		return -1
	}
	w := append([]int64(nil), v...)
	sort.Slice(w, func(i, j int) bool { return w[i] < w[j] })
	return w[(p*len(w)+99)/100-1]
}

// Cache the nominated path label. Temporary
// candidates expire independently of an established, healthy data path.
func (n *edge) activate(a netip.AddrPort) {
	n.last = time.Now()
	if n.active == a {
		return
	}
	n.active = a
	n.switched = n.last
	n.offer = netip.AddrPort{}
	// Start a new epoch. Never report RTT from the old route or its standby checks.
	for addr := range n.paths {
		if addr != a {
			delete(n.paths, addr)
		}
	}
	if p := n.paths[a]; p != nil {
		p.samples = p.samples[len(p.samples)-1:]
	}
	n.relay.wantStream = false
	n.relay.began = time.Time{}
	n.relay.ack = time.Time{}
	n.mode = "direct-public"
	switch {
	case n.active == icePath:
		n.mode = n.ice.mode
	case n.active == n.lan:
		n.mode = "direct-lan"
	case n.active.Addr().Is6():
		n.mode = "direct-ipv6"
	case n.active == n.mapped:
		n.mode = "direct-mapped"
	case n.active == n.learned:
		n.mode = "direct-reflexive"
	}
}
func (c *Client) Stats() map[byte]Measure {
	c.Lock()
	defer c.Unlock()
	m := map[byte]Measure{}
	for i, n := range c.peers {
		mode := "probing"
		var samples []int64
		if n.active.IsValid() {
			mode = n.mode
			if p := n.paths[n.active]; p != nil {
				samples = p.samples
			}
		} else if n.relay.ready(time.Now()) {
			mode = n.relay.mode()
		}
		m[i] = Measure{mode, c.mapping, n.direct, n.relay.received, pct(samples, 50), pct(samples, 95), len(samples)}
	}
	return m
}
func (c *Client) Close() {
	c.stop()
	c.u.Close()
	c.Lock()
	if c.u6 != nil {
		c.u6.Close()
	}
	c.Unlock()
	c.wg.Wait()
	if c.ice.mux != nil {
		c.ice.mux.Close()
	}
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
