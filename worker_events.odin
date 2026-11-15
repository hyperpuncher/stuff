#+build linux
package main

import "core:fmt"
import linux "core:sys/linux"
import sdl "vendor:sdl3"

// One nonblocking eventfd wakes a worker's ppoll. Writes add up, one read clears.
wake_open :: proc() -> (linux.Fd, bool) {
	fd, err := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	return fd, err == .NONE
}

// Wake a worker without losing a signal to EINTR.
wake_fd :: proc(fd: linux.Fd) {
	value := u64(1)
	for {
		_, err := linux.write(fd, (cast([^]u8)&value)[:8])
		if err != .EINTR {break}
	}
}

// Clear the counter after a wake, before waiting again.
wake_drain :: proc(fd: linux.Fd) {
	value: [8]u8
	_, _ = linux.read(fd, value[:])
}

// A ppoll wait built from a millisecond deadline; zero returns immediately.
poll_timeout :: proc(ms: u64) -> linux.Time_Spec {
	return {time_sec = uint(ms / 1000), time_nsec = uint(ms % 1000) * 1_000_000}
}

// A registered SDL event for one service, or false when SDL has none left.
ui_event :: proc() -> (sdl.EventType, bool) {
	event := sdl.RegisterEvents(1)
	return sdl.EventType(event), event != 0
}

// Wake the UI through SDL. Services use one registered event each.
notify_ui :: proc(event: sdl.EventType, description: string) {
	e := sdl.Event {
		type = event,
	}
	if !sdl.PushEvent(&e) {
		fmt.eprintfln("cannot deliver %s: %s", description, string(sdl.GetError()))
	}
}
