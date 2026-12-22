package main

import (
	"fmt"
	"syscall"
	"unsafe"
)

const (
	esSystemRequired  uintptr = 0x00000001
	esDisplayRequired uintptr = 0x00000002
)

var (
	lockWorkStation         = user32.NewProc("LockWorkStation")
	setThreadExecutionState = kernel32.NewProc("SetThreadExecutionState")
)

func lockWindows() error {
	if ok, _, err := lockWorkStation.Call(); ok == 0 {
		if err != nil && err != syscall.Errno(0) {
			return fmt.Errorf("LockWorkStation: %w", err)
		}
		return fmt.Errorf("LockWorkStation failed")
	}
	return nil
}

// pulseKeepAwake resets both Windows display/system timers and the corporate GPO
// inactivity lock timer (GetLastInputInfo) via a harmless F15 key-up pulse.
func pulseKeepAwake() {
	setThreadExecutionState.Call(esSystemRequired | esDisplayRequired)
	var entry input
	entry.kind = 1
	k := (*keyboardInput)(unsafe.Pointer(&entry.mouse))
	k.virtualKey = 0x7E // VK_F15
	k.flags = 2         // KEYEVENTF_KEYUP (invisible, no app reacts to key-up only)
	_ = inject(&entry)
}
