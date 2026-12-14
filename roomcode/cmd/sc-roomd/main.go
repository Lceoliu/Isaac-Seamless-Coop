package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/subtle"
	"crypto/tls"
	"encoding/base32"
	"encoding/json"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"seamlesscoop/roomcode/wire"
	"strings"
	"sync"
	"time"
)

// Room IDs are one-based; the host is member 1.
const maxMembers = 10

type member struct {
	ice          bool
	ice4         netip.AddrPort
	ice6, iceLAN uint16
	iceSeen      time.Time
	iceWindow    wire.Window
	key          []byte
	secret, edge string
	local, addr  netip.AddrPort
	auto         bool
	mapped, v6   netip.AddrPort
	fallback     bool
	streams      uint16
	relay        relayState
	candidatesAt time.Time
	last         time.Time
	rx           wire.Window
}
type room struct {
	id   uint64
	code string
	m    [maxMembers + 1]*member
}
type server struct {
	sync.Mutex
	byCode  map[string]*room
	rooms   map[uint64]*room
	secret  []byte
	noRelay bool
	rates   map[string]int
	last    int64
}

func (s *server) sweep(now time.Time) {
	for id, r := range s.rooms {
		if now.Sub(r.m[1].last) > 90*time.Second {
			r.closeStreams()
			delete(s.byCode, r.code)
			delete(s.rooms, id)
			continue
		}
		for i := 2; i <= maxMembers; i++ {
			if m := r.m[i]; m != nil && now.Sub(m.last) > 90*time.Second {
				m.relay.close()
				r.m[i] = nil
			}
		}
	}
}
func (s *server) ServeHTTP(w http.ResponseWriter, h *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if h.URL.Path == "/v1/relay" {
		s.serveStream(w, h)
		return
	}
	if h.Method != "POST" {
		http.Error(w, "POST required", 405)
		return
	}
	h.Body = http.MaxBytesReader(w, h.Body, 1024)
	body, err := io.ReadAll(h.Body)
	if err != nil {
		http.Error(w, "bad request body", 400)
		return
	}
	s.Lock()
	defer s.Unlock()
	now := time.Now()
	switch h.URL.Path {
	case "/v1/open":
		ip, _, _ := net.SplitHostPort(h.RemoteAddr)
		minute := now.Unix() / 60
		if minute != s.last {
			s.rates = map[string]int{}
			s.last = minute
		}
		if s.rates[ip] >= 32 || len(s.rates) >= 4096 {
			http.Error(w, "try later", 429)
			return
		}
		s.rates[ip]++
		var req wire.Request
		if json.NewDecoder(bytes.NewReader(body)).Decode(&req) != nil {
			http.Error(w, "bad request", 400)
			return
		}
		if req.DirectOnly == req.Fallback || req.Private {
			http.Error(w, "Unsupported room transport. Update Seamless Coop.", http.StatusConflict)
			return
		}
		var r *room
		slot := 1
		if req.Code == "" {
			if len(s.rooms) >= 256 {
				http.Error(w, "full", 503)
				return
			}
			r = &room{id: wire.Number(wire.Random(8)), code: base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(wire.Random(8))}
			s.rooms[r.id] = r
			s.byCode[r.code] = r
		} else {
			r = s.byCode[strings.ToUpper(strings.TrimSpace(req.Code))]
			if r == nil {
				http.Error(w, "unknown or expired room", 404)
				return
			}
			for slot = 2; slot <= maxMembers && r.m[slot] != nil; slot++ {
			}
			if slot > maxMembers {
				http.Error(w, "room full", 409)
				return
			}
		}
		m := &member{fallback: req.Fallback && !s.noRelay, secret: wire.Key(), edge: wire.Key(), local: wire.PrivateCandidate(req.Local), last: now}
		m.key = wire.Bytes(m.secret)
		r.m[slot] = m
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(wire.Cred{ICE: true, Fallback: m.fallback, Room: r.id, Slot: byte(slot), Key: m.secret, Code: r.code})
	case "/v1/peers", "/v1/leave":
		var a wire.Poll
		if json.NewDecoder(bytes.NewReader(body)).Decode(&a) != nil || a.Slot < 1 || a.Slot > maxMembers {
			http.Error(w, "bad request", 400)
			return
		}
		r := s.rooms[a.Room]
		if r == nil || r.m[a.Slot] == nil || subtle.ConstantTimeCompare([]byte(h.Header.Get("Authorization")), []byte("Bearer "+r.m[a.Slot].secret)) != 1 {
			http.Error(w, "expired", 403)
			return
		}
		m := r.m[a.Slot]
		if h.URL.Path == "/v1/leave" {
			if a.Slot == 1 {
				delete(s.rooms, r.id)
				r.closeStreams()
				delete(s.byCode, r.code)
			} else {
				m.relay.close()
				r.m[a.Slot] = nil
			}
			w.WriteHeader(204)
			return
		}
		m.last = now
		m.auto = a.Auto
		m.ice, m.ice6, m.iceLAN = a.ICE, a.ICE6, a.ICELAN
		m.mapped = gatewayCandidate(a.Mapped, m.addr.Addr())
		m.v6 = wire.IPv6Candidate(a.IPv6)
		m.candidatesAt = now
		v := wire.View{}
		m.streams = a.Streams
		for i := 1; i <= maxMembers; i++ {
			n := r.m[i]
			if n == nil || byte(i) == a.Slot || (i != 1 && a.Slot != 1) {
				continue
			}
			k := n.edge
			if i == 1 {
				k = m.edge
			}
			p := wire.Peer{Slot: byte(i), Key: k}
			// Only new, mutually opted-in peers can negotiate a path without
			// IPv4 UDP registration. Never invent an endpoint from an HTTP port.
			p.Fallback = m.fallback && n.fallback
			registered := m.addr.IsValid() && n.addr.IsValid()
			if !registered && !p.Fallback {
				continue
			}
			if n.addr.IsValid() {
				p.Public = n.addr.String()
			}
			if p.Fallback {
				p.Stream = !registered || m.streams&(1<<i) != 0 || n.streams&(1<<a.Slot) != 0
			}
			if m.auto && n.auto && now.Sub(n.candidatesAt) < 6*time.Second {
				p.Auto = true
				if m.ice && n.ice {
					if m.ice4.IsValid() && n.ice4.IsValid() && now.Sub(m.iceSeen) < 24*time.Second && now.Sub(n.iceSeen) < 24*time.Second {
						p.ICE4 = n.ice4.String()
					}
					if m.v6.IsValid() && n.v6.IsValid() && m.ice6 >= 1024 && n.ice6 >= 1024 {
						p.ICE6 = n.ice6
					}
				}
				if m.v6.IsValid() && n.v6.IsValid() {
					p.IPv6 = n.v6.String()
				}
				if registered && shareGateway(m, n) {
					p.Mapped = n.mapped.String()
				}
			}
			if registered && m.addr.Addr() == n.addr.Addr() && m.local.IsValid() && n.local.IsValid() && netip.PrefixFrom(m.local.Addr(), 24).Contains(n.local.Addr()) {
				p.LAN = n.local.String()
				// Same trust boundary as native LAN. Never use a client-supplied public address.
				if p.Auto && m.ice && n.ice && m.iceLAN >= 1024 && n.iceLAN >= 1024 {
					p.ICELAN = n.iceLAN
				}
			}
			v.Peers = append(v.Peers, p)
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(v)
	default:
		http.NotFound(w, h)
	}
}

// A public lease may only replace the port on the registered address.
func gatewayCandidate(s string, observed netip.Addr) netip.AddrPort {
	a, err := netip.ParseAddrPort(s)
	if err != nil || !a.Addr().Is4() || a.Port() < 1024 || !a.Addr().IsGlobalUnicast() ||
		(!wire.InsideNAT(a.Addr()) && a.Addr() != observed) {
		return netip.AddrPort{}
	}
	return a
}

func shareGateway(me, peer *member) bool {
	a := peer.mapped.Addr()
	if !a.IsValid() || a == me.mapped.Addr() {
		return false
	}
	if !wire.InsideNAT(a) {
		return a == peer.addr.Addr() && peer.mapped != peer.addr
	}
	// An overlapping private prefix alone is not evidence of a shared network.
	return me.addr.Addr() == peer.addr.Addr()
}

func (s *server) packet(b []byte, addr netip.AddrPort) ([]byte, netip.AddrPort) {
	s.Lock()
	defer s.Unlock()
	if wire.IsRelay(b) {
		return s.forward(b, addr, nil)
	}
	if !wire.Valid(b) || (b[4] != wire.Register && b[4] != wire.ICERegister) {
		return nil, addr
	}
	r := s.rooms[wire.Number(b[8:])]
	src := b[5]
	if r == nil || src == 0 || src > maxMembers {
		return nil, addr
	}
	m := r.m[src]
	if m == nil || !wire.Verify(m.key, b) {
		return nil, addr
	}
	window := &m.rx
	if b[4] == wire.ICERegister {
		window = &m.iceWindow
	}
	if !window.Accept(wire.Number(b[16:])) {
		return nil, addr
	}
	payload := b[wire.Header : len(b)-16]
	now := time.Now()
	if len(payload) != 16 {
		return nil, addr
	}
	cookie := wire.Tag(s.secret, append(append([]byte(addr.String()), m.key...), byte(now.Unix()/15)))
	prev := wire.Tag(s.secret, append(append([]byte(addr.String()), m.key...), byte(now.Unix()/15-1)))
	if hmac.Equal(payload, cookie) || hmac.Equal(payload, prev) {
		if b[4] == wire.ICERegister {
			m.ice4, m.iceSeen = addr, now
		} else {
			m.addr = addr
		}
		m.last = now
		return nil, addr
	}
	h := wire.Prefix(wire.Challenge, 0, src, r.id, wire.Number(b[16:]))
	return wire.Sign(m.key, append(h, cookie...)), addr
}
func main() {
	addr := flag.String("listen", ":3479", "TCP TLS and UDP")
	cert := flag.String("cert", "", "TLS certificate")
	key := flag.String("key", "", "TLS private key")
	directOnly := flag.Bool("direct-only", false, "disable automatic room relay")
	flag.Parse()
	u, e := net.ListenUDP("udp4", mustAddr(*addr))
	if e != nil {
		log.Fatal(e)
	}
	s := &server{noRelay: *directOnly, byCode: map[string]*room{}, rooms: map[uint64]*room{}, secret: wire.Random(32)}
	go func() {
		var b [wire.Max + 1]byte
		for {
			n, src, e := u.ReadFromUDPAddrPort(b[:])
			if e != nil {
				log.Fatal(e)
			}
			if out, to := s.packet(b[:n], src); len(out) > 0 {
				if _, e = u.WriteToUDPAddrPort(out, to); e != nil {
					log.Print(e)
				}
			}
		}
	}()
	go func() {
		for now := range time.Tick(15 * time.Second) {
			s.Lock()
			s.sweep(now)
			s.Unlock()
		}
	}()
	srv := http.Server{Addr: *addr, Handler: s, ReadTimeout: 5 * time.Second, WriteTimeout: 5 * time.Second, IdleTimeout: 20 * time.Second, MaxHeaderBytes: 4096, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS13}}
	log.Printf("room service ready TCP/TLS and UDP %s", *addr)
	log.Fatal(srv.ListenAndServeTLS(*cert, *key))
}
func mustAddr(s string) *net.UDPAddr {
	a, e := net.ResolveUDPAddr("udp4", s)
	if e != nil {
		log.Fatal(e)
	}
	return a
}
