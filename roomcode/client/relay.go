package client

import (
	"context"
	"encoding/binary"
	"net/http"
	"strconv"
	"time"

	"github.com/coder/websocket"
	"seamlesscoop/roomcode/wire"
)

const fallbackDelay = 1500 * time.Millisecond

type relayPath struct {
	allowed, stream, wantStream bool
	began, ack                  time.Time
	received                    uint64
	rx                          wire.Window
}

func (p *relayPath) ready(now time.Time) bool {
	return p.allowed && now.Sub(p.ack) < 1500*time.Millisecond
}
func (p *relayPath) mode() string {
	if p.stream {
		return "relay-tls"
	}
	return "relay-udp"
}

// A stream is shared only by edges requiring TLS. Direct peers and UDP
// relay peers do not wait for a TLS handshake or a queued write.
func (c *Client) manageStream(needed bool, now time.Time) {
	if !needed {
		if c.stopStream != nil {
			c.stopStream()
		}
		return
	}
	if c.stopStream != nil || now.Before(c.retryStream) {
		return
	}
	ctx, cancel := context.WithCancel(c.ctx)
	c.stopStream = cancel
	cred := c.cred
	c.wg.Add(1)
	go func() {
		defer c.wg.Done()
		defer cancel()
		defer func() {
			c.Lock()
			c.stream = nil
			c.stopStream = nil
			c.retryStream = time.Now().Add(time.Second)
			c.Unlock()
		}()
		header := http.Header{}
		header.Set("Authorization", "Bearer "+cred.Key)
		header.Set("X-SC-Room", strconv.FormatUint(cred.Room, 10))
		header.Set("X-SC-Slot", strconv.Itoa(int(cred.Slot)))
		dial, end := context.WithTimeout(ctx, 3*time.Second)
		conn, _, err := websocket.Dial(dial, "wss://"+Endpoint+"/v1/relay", &websocket.DialOptions{HTTPClient: c.http, HTTPHeader: header})
		end()
		if err != nil {
			return
		}
		stream := wire.NewStream(ctx)
		c.Lock()
		c.stream = stream
		c.Unlock()
		stream.Run(conn, func(b []byte) {
			c.Lock()
			c.receiveRelay(b, true)
			c.Unlock()
		})
	}()
}

func (c *Client) sendRelay(n *edge, id, kind byte, data []byte) bool {
	if !n.relay.allowed || n.relay.stream && c.stream == nil {
		return false
	}
	frame := wire.Sign(c.auth, wire.Seal(n.c, c.header(kind, id), data))
	if n.relay.stream {
		return c.stream.Send(frame)
	}
	return c.write(frame, c.srv)
}

func (c *Client) probeRelay(n *edge, id byte, now time.Time) bool {
	p := &n.relay
	if !p.allowed || n.active.IsValid() || now.Sub(n.started) < fallbackDelay {
		return false
	}
	if p.began.IsZero() {
		p.began = now
	}
	if !p.stream && now.Sub(p.began) > fallbackDelay && !p.ready(now) {
		p.wantStream = true
	}
	var b [8]byte
	token := c.seq + 1
	binary.BigEndian.PutUint64(b[:], token)
	if c.sendRelay(n, id, wire.RelayCheck, b[:]) {
		n.pending[token] = sent{at: now}
	}
	return p.stream || p.wantStream
}

// Membership MAC and peer cipher are both mandatory. A forwarded packet
// can never learn a direct endpoint or nominate the rendezvous service.
func (c *Client) receiveRelay(b []byte, stream bool) {
	if !wire.IsRelay(b) || b[6] != c.cred.Slot || wire.Number(b[8:]) != c.cred.Room {
		return
	}
	id := b[5]
	n := c.peers[id]
	if n == nil || !n.relay.allowed || n.relay.stream != stream || !wire.Verify(c.auth, b) {
		return
	}
	data, err := wire.Open(n.c, b[:len(b)-16])
	if err != nil || !n.relay.rx.Accept(wire.Number(b[16:])) {
		return
	}
	switch b[4] {
	case wire.RelayCheck:
		if len(data) == 8 {
			c.sendRelay(n, id, wire.RelayAck, data)
		}
	case wire.RelayAck:
		if len(data) != 8 {
			return
		}
		token := wire.Number(data)
		sent, ok := n.pending[token]
		if !ok || sent.addr.IsValid() || time.Since(sent.at) > 1500*time.Millisecond {
			return
		}
		delete(n.pending, token)
		if n.active.IsValid() {
			return
		}
		n.relay.ack = time.Now()
		if id == 1 && c.state == 0 {
			c.state = 1
		}
	case wire.RelayData:
		if len(data) == 0 || len(data) > 1200 || !n.relay.ready(time.Now()) {
			return
		}
		n.relay.received++
		c.deliver(id, data)
	}
}
