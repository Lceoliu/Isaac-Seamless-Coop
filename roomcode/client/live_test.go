package client

import (
	"fmt"
	"os"
	"testing"
	"time"
)

func TestLiveMixed(t *testing.T) {
	if os.Getenv("SC_PUBLIC_SMOKE") != "1" {
		t.Skip("explicit public endpoint test")
	}
	start := func(code string, private bool) *Client {
		c, e := Start(code, private, nil)
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(c.Close)
		return c
	}
	host := start("", false)
	wait := func(ok func() bool) {
		d := time.Now().Add(16 * time.Second)
		for time.Now().Before(d) {
			if ok() {
				return
			}
			time.Sleep(100 * time.Millisecond)
		}
		t.Fatal("timeout", host.Stats())
	}
	wait(func() bool {
		s, e, _, _ := host.Status()
		if s < 0 {
			t.Fatal(e)
		}
		return s == 1
	})
	_, _, code, _ := host.Status()
	guests := []*Client{}
	for i := 0; i < 3; i++ {
		g := start(code, i == 2)
		guests = append(guests, g)
		wait(func() bool {
			s, e, _, _ := g.Status()
			if s < 0 {
				t.Fatal(e)
			}
			return s == 1
		})
	}
	traffic := func() {
		for _, g := range guests {
			g.Send(1, []byte("guest"))
			_, _, _, id := g.Status()
			host.Send(id, []byte("host"))
		}
	}
	wait(func() bool {
		traffic()
		s := host.Stats()
		return s[2].DirectRX > 0 && s[3].DirectRX > 0 && s[4].RelayRX > 0
	})
	for i := 0; i < 30; i++ {
		traffic()
		time.Sleep(100 * time.Millisecond)
	}
	fmt.Println("before", host.Stats())
	guests[0].Block(1, true)
	wait(func() bool {
		traffic()
		s := host.Stats()
		return s[2].Mode == "relay" && s[3].Mode != "relay" && s[4].Mode == "relay" && s[2].RelayRX > 0
	})
	fmt.Println("after", host.Stats())
}
