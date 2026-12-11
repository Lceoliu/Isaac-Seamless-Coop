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

type member struct {
	key          []byte
	secret, edge string
	local, addr  netip.AddrPort
	private      bool
	last         time.Time
	rx           wire.Window
	budget       int
	second       int64
}
type room struct {
	id   uint64
	code string
	m    [5]*member
}
type server struct {
	sync.Mutex
	byCode map[string]*room
	rooms  map[uint64]*room
	secret []byte
	rates  map[string]int
	last   int64
}

func (s *server) sweep(now time.Time) {
	for id, r := range s.rooms {
		if now.Sub(r.m[1].last) > 90*time.Second {
			delete(s.byCode, r.code)
			delete(s.rooms, id)
			continue
		}
		for i := 2; i <= 4; i++ {
			if m := r.m[i]; m != nil && now.Sub(m.last) > 90*time.Second {
				r.m[i] = nil
			}
		}
	}
}
func (s *server) ServeHTTP(w http.ResponseWriter, h *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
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
			for slot = 2; slot <= 4 && r.m[slot] != nil; slot++ {
			}
			if slot > 4 {
				http.Error(w, "room full", 409)
				return
			}
		}
		m := &member{secret: wire.Key(), edge: wire.Key(), local: wire.PrivateCandidate(req.Local), private: req.Private, last: now}
		m.key = wire.Bytes(m.secret)
		r.m[slot] = m
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(wire.Cred{Room: r.id, Slot: byte(slot), Key: m.secret, Code: r.code})
	case "/v1/peers", "/v1/leave":
		var a struct {
			Room uint64
			Slot byte
		}
		if json.NewDecoder(bytes.NewReader(body)).Decode(&a) != nil || a.Slot < 1 || a.Slot > 4 {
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
				delete(s.byCode, r.code)
			} else {
				r.m[a.Slot] = nil
			}
			w.WriteHeader(204)
			return
		}
		m.last = now
		v := wire.View{}
		for i := 1; i <= 4; i++ {
			n := r.m[i]
			if n == nil || byte(i) == a.Slot || (i != 1 && a.Slot != 1) || !n.addr.IsValid() || !m.addr.IsValid() {
				continue
			}
			k := n.edge
			if i == 1 {
				k = m.edge
			}
			p := wire.Peer{Slot: byte(i), Key: k}
			if !m.private && !n.private {
				p.Public = n.addr.String()
				if m.addr.Addr() == n.addr.Addr() && m.local.IsValid() && n.local.IsValid() && netip.PrefixFrom(m.local.Addr(), 24).Contains(n.local.Addr()) {
					p.LAN = n.local.String()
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
func (s *server) packet(b []byte, addr netip.AddrPort) ([]byte, netip.AddrPort) {
	s.Lock()
	defer s.Unlock()
	if !wire.Valid(b) {
		return nil, addr
	}
	r := s.rooms[wire.Number(b[8:])]
	src, dst := b[5], b[6]
	if r == nil || src == 0 || src > 4 {
		return nil, addr
	}
	m := r.m[src]
	if m == nil || !wire.Verify(m.key, b) || !m.rx.Accept(wire.Number(b[16:])) {
		return nil, addr
	}
	payload := b[wire.Header : len(b)-16]
	now := time.Now()
	switch b[4] {
	case wire.Register:
		if len(payload) != 16 {
			return nil, addr
		}
		cookie := wire.Tag(s.secret, append(append([]byte(addr.String()), m.key...), byte(now.Unix()/15)))
		prev := wire.Tag(s.secret, append(append([]byte(addr.String()), m.key...), byte(now.Unix()/15-1)))
		if hmac.Equal(payload, cookie) || hmac.Equal(payload, prev) {
			m.addr = addr
			m.last = now
			return nil, addr
		}
		h := wire.Prefix(wire.Challenge, 0, src, r.id, wire.Number(b[16:]))
		return wire.Sign(m.key, append(h, cookie...)), addr
	case wire.Relay:
		if m.addr != addr || dst == 0 || dst > 4 || dst == src || (src != 1 && dst != 1) || r.m[dst] == nil || !r.m[dst].addr.IsValid() || !wire.Valid(payload) || payload[5] != src || payload[6] != dst || wire.Number(payload[8:]) != r.id {
			return nil, addr
		}
		if now.Unix() != m.second {
			m.second = now.Unix()
			m.budget = 2 << 20
		}
		if len(b) > m.budget {
			return nil, addr
		}
		m.budget -= len(b)
		return payload, r.m[dst].addr
	}
	return nil, addr
}
func main() {
	addr := flag.String("listen", ":3479", "TCP TLS and UDP")
	cert := flag.String("cert", "", "TLS certificate")
	key := flag.String("key", "", "TLS private key")
	flag.Parse()
	u, e := net.ListenUDP("udp4", mustAddr(*addr))
	if e != nil {
		log.Fatal(e)
	}
	s := &server{byCode: map[string]*room{}, rooms: map[uint64]*room{}, secret: wire.Random(32)}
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
