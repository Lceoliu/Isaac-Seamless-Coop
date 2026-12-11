// sc-pathcheck measures a consenting room-code pair without loading game state.
// The host prints an invite; the guest reads it from stdin so it never appears in process arguments.
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"seamlesscoop/roomcode/client"
	"strings"
	"time"
)

func run() error {
	guest := flag.Bool("join", false, "read invite from stdin")
	secs := flag.Duration("sample", 20*time.Second, "measurement duration")
	flag.Parse()
	code := ""
	if *guest {
		b, e := bufio.NewReader(os.Stdin).ReadString('\n')
		if e != nil {
			return e
		}
		code = strings.TrimSpace(b)
		if len(code) != 13 {
			return fmt.Errorf("invalid code")
		}
	}
	c, e := client.Start(code, false, nil)
	if e != nil {
		return e
	}
	defer c.Close()
	end := time.Now().Add(50 * time.Second)
	shown := false
	var started time.Time
	var b [1200]byte
	for time.Now().Before(end) {
		s, reason, invite, id := c.Status()
		if s < 0 {
			return fmt.Errorf("%s", reason)
		}
		if s == 1 && !shown {
			shown = true
			if !*guest {
				fmt.Println("INVITE", invite)
			}
		}
		peer := byte(1)
		if id == 1 {
			peer = 2
		}
		if s == 1 {
			c.Send(peer, []byte("paired path measurement"))
			for {
				_, k := c.Read(b[:])
				if k <= 0 {
					break
				}
				if started.IsZero() {
					started = time.Now()
				}
			}
		}
		if !started.IsZero() && time.Since(started) >= *secs {
			v, e := json.Marshal(c.Stats())
			if e != nil {
				return e
			}
			fmt.Println(string(v))
			return nil
		}
		time.Sleep(50 * time.Millisecond)
	}
	return fmt.Errorf("no verified traffic within timeout")
}
func main() {
	if e := run(); e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
