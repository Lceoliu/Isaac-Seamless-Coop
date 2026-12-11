package main

/*
#include <stdint.h>
#include <windows.h>
static inline void wakeRoom(uintptr_t ev){if(ev) SetEvent((HANDLE)ev);}
*/
import "C"
import (
	"encoding/json"
	"runtime/cgo"
	"seamlesscoop/roomcode/client"
	"unsafe"
)

func cptr(v C.uintptr_t) *client.Client { return cgo.Handle(v).Value().(*client.Client) }

//export RCStart
func RCStart(code *C.char, private C.int, event C.uintptr_t) C.uintptr_t {
	c, e := client.Start(C.GoString(code), private != 0, func() { C.wakeRoom(event) })
	if e != nil {
		return 0
	}
	return C.uintptr_t(cgo.NewHandle(c))
}

//export RCStop
func RCStop(h C.uintptr_t) { cptr(h).Close(); cgo.Handle(h).Delete() }

//export RCRead
func RCRead(h C.uintptr_t, src *C.uchar, b *C.uchar, n C.int) C.int {
	s, l := cptr(h).Read(unsafe.Slice((*byte)(unsafe.Pointer(b)), int(n)))
	*src = C.uchar(s)
	return C.int(l)
}

//export RCSend
func RCSend(h C.uintptr_t, slot C.uchar, b *C.uchar, n C.int) C.int {
	if cptr(h).Send(byte(slot), unsafe.Slice((*byte)(unsafe.Pointer(b)), int(n))) {
		return n
	}
	return 0
}
func out(b *C.char, n C.int, s string) {
	if n < 1 {
		return
	}
	a := unsafe.Slice((*byte)(unsafe.Pointer(b)), int(n))
	l := copy(a[:len(a)-1], s)
	a[l] = 0
}

//export RCStatus
func RCStatus(h C.uintptr_t, b *C.char, n C.int, slot *C.uchar) C.int {
	state, e, code, id := cptr(h).Status()
	if e != "" {
		code = e
	}
	out(b, n, code)
	*slot = C.uchar(id)
	return C.int(state)
}

//export RCStats
func RCStats(h C.uintptr_t, b *C.char, n C.int) {
	s, _ := json.Marshal(cptr(h).Stats())
	out(b, n, string(s))
}

//export RCLabDrop
func RCLabDrop(h C.uintptr_t, id C.uchar, enable C.int) { cptr(h).Block(byte(id), enable != 0) }
func main()                                             {}
