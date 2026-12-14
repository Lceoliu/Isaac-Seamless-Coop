// Package wire defines the authenticated outer datagram format. ENet bytes are opaque.
package wire

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"net/netip"
)

const Header = 24
const Max = 1280
const (
	Register byte = iota + 1
	Challenge
	Relay
	Probe
	Pong
	Data
	Nominate
	Confirm
	RelayCheck
	RelayAck
	RelayData
	// Direct-only upgrade handshake. Older peers ignore these kinds.
	PathOffer
	PathReady
	ICERegister
)

type Cred struct {
	ICE       bool `json:"ICE,omitempty"`
	Room      uint64
	Slot      byte
	Key, Code string
	Fallback  bool
}
type Request struct {
	Code       string
	DirectOnly bool
	Fallback   bool
	Private    bool
	Local      string
}

// Poll adds optional candidates to the existing authenticated peer refresh.
// Older clients use only Room and Slot.
type Poll struct {
	ICELAN       uint16 `json:"ICELAN,omitempty"`
	ICE          bool   `json:"ICE,omitempty"`
	ICE6         uint16 `json:"ICE6,omitempty"`
	Room         uint64
	Slot         byte
	Auto         bool
	Mapped, IPv6 string
	Streams      uint16
}
type Peer struct {
	ICELAN      uint16 `json:"ICELAN,omitempty"`
	ICE4        string `json:"ICE4,omitempty"`
	ICE6        uint16 `json:"ICE6,omitempty"`
	Slot        byte
	Key         string
	Public, LAN string
	Auto        bool   `json:"Auto,omitempty"`
	Mapped      string `json:"Mapped,omitempty"`
	Fallback    bool
	Stream      bool
	IPv6        string `json:"IPv6,omitempty"`
}
type View struct{ Peers []Peer }

func Random(n int) []byte {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return b
}
func Key() string           { return hex.EncodeToString(Random(32)) }
func Bytes(k string) []byte { b, _ := hex.DecodeString(k); return b }
func Prefix(kind, from, to byte, room, seq uint64) []byte {
	b := make([]byte, Header)
	copy(b, "SCR1")
	b[4] = kind
	b[5] = from
	b[6] = to
	binary.BigEndian.PutUint64(b[8:], room)
	binary.BigEndian.PutUint64(b[16:], seq)
	return b
}
func Valid(b []byte) bool       { return len(b) >= Header+16 && len(b) <= Max && string(b[:4]) == "SCR1" }
func Number(b []byte) uint64    { return binary.BigEndian.Uint64(b) }
func Tag(key, b []byte) []byte  { h := hmac.New(sha256.New, key); h.Write(b); return h.Sum(nil)[:16] }
func Sign(key, b []byte) []byte { return append(b, Tag(key, b)...) }
func Verify(key, b []byte) bool {
	return Valid(b) && hmac.Equal(Tag(key, b[:len(b)-16]), b[len(b)-16:])
}
func Cipher(key []byte) cipher.AEAD {
	blk, e := aes.NewCipher(key)
	if e != nil {
		panic(e)
	}
	c, e := cipher.NewGCM(blk)
	if e != nil {
		panic(e)
	}
	return c
}
func Nonce(h []byte) []byte                     { var n [12]byte; n[0] = h[5]; copy(n[4:], h[16:24]); return n[:] }
func Seal(c cipher.AEAD, h, data []byte) []byte { return c.Seal(h, Nonce(h), data, h) }
func Open(c cipher.AEAD, b []byte) ([]byte, error) {
	return c.Open(nil, Nonce(b), b[Header:], b[:Header])
}

type Window struct{ Top, Bits uint64 }

func (w *Window) Accept(seq uint64) bool {
	if seq == 0 {
		return false
	}
	if seq > w.Top {
		w.Bits = (w.Bits << (seq - w.Top)) | 1
		w.Top = seq
		return true
	}
	d := w.Top - seq
	if d >= 64 || w.Bits&(1<<d) != 0 {
		return false
	}
	w.Bits |= 1 << d
	return true
}
func PrivateCandidate(s string) netip.AddrPort {
	a, e := netip.ParseAddrPort(s)
	if e != nil || !a.Addr().Is4() || !a.Addr().IsPrivate() || a.Port() < 1024 {
		return netip.AddrPort{}
	}
	return a
}

var shared = netip.MustParsePrefix("100.64.0.0/10")
var globalV6 = netip.MustParsePrefix("2000::/3")

func InsideNAT(a netip.Addr) bool { return a.Is4() && (a.IsPrivate() || shared.Contains(a)) }
func IPv6Candidate(s string) netip.AddrPort {
	a, err := netip.ParseAddrPort(s)
	if err != nil || a.Port() < 1024 || a.Addr().Zone() != "" || !globalV6.Contains(a.Addr()) {
		return netip.AddrPort{}
	}
	return a
}
