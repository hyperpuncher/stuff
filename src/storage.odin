#+build linux
package main

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import linux "core:sys/linux"
import "core:thread"
import sdl "vendor:sdl3"

Storage_Result :: struct {
	kind:        enum {
		Disks,
		Space,
		Operation,
		Files,
		Progress,
		Watch_Reset,
	},
	disks:       [dynamic]Disk,
	path, error: string,
	space:       Space_Info,
	op:          ^Disk_Operation,
	files:       ^File_Operation, // Borrowed for Progress; owned for Files.
	progress:    File_Progress,
}

// Requests and results are owned. The mutex protects only shared queue/state
// handoffs. All filesystem, udev, and D-Bus work runs without this lock.
Storage :: struct {
	mutex:                                   sync.Mutex,
	allocator:                               mem.Allocator,
	worker:                                  ^thread.Thread,
	wake:                                    linux.Fd,
	event:                                   sdl.EventType,
	path:                                    string,
	visible, stop, refresh, space_requested: bool,
	op:                                      ^Disk_Operation,
	results:                                 [dynamic]Storage_Result,
}

storage_result_destroy :: proc(result: Storage_Result) {
	disks_destroy(result.disks)
	delete(result.path)
	delete(result.error)
	disk_operation_destroy(result.op)
	if result.kind == .Files {file_operation_destroy(result.files)}
}

storage_wake :: proc(s: ^Storage) {
	wake_fd(s.wake)
}

storage_publish :: proc(s: ^Storage, result: Storage_Result) {
	sync.mutex_lock(&s.mutex)
	// Keep at most one pending snapshot per job, even if the UI is busy.
	if result.kind == .Progress {
		for &pending in s.results {
			if pending.kind == .Progress && pending.files == result.files {
				pending.progress = result.progress
				sync.mutex_unlock(&s.mutex)
				return
			}
		}
	}
	wake := len(s.results) == 0
	append(&s.results, result)
	sync.mutex_unlock(&s.mutex)
	if !wake {return}
	notify_ui(s.event, "storage update")
}

storage_start :: proc(path: string) -> ^Storage {
	event, registered := ui_event()
	if !registered {return nil}
	wake, opened := wake_open()
	if !opened {return nil}
	assert(dbus_threads_init_default() != 0)
	s := new(Storage)
	s.allocator, s.wake, s.event = context.allocator, wake, event
	s.path = strings.clone(path)
	s.visible, s.refresh, s.space_requested = true, true, true
	s.worker = thread.create_and_start_with_data(s, storage_worker, name = "stuff-storage")
	if s.worker == nil {linux.close(wake); delete(s.path); free(s); return nil}
	return s
}

storage_path :: proc(s: ^Storage, path: string) {
	if s == nil {return}
	sync.mutex_lock(&s.mutex)
	changed := s.path != path
	if changed {replace_owned(&s.path, path); s.space_requested = true}
	sync.mutex_unlock(&s.mutex)
	if changed {storage_wake(s)}
}

storage_visible :: proc(s: ^Storage, visible: bool) {
	if s == nil {return}
	sync.mutex_lock(&s.mutex)
	changed := s.visible != visible
	if changed {s.visible = visible; s.space_requested = visible}
	sync.mutex_unlock(&s.mutex)
	if changed {storage_wake(s)}
}

storage_refresh :: proc(s: ^Storage) {
	if s == nil {return}
	sync.mutex_lock(&s.mutex)
	s.refresh, s.space_requested = true, true
	sync.mutex_unlock(&s.mutex)
	storage_wake(s)
}

storage_submit :: proc(s: ^Storage, op: ^Disk_Operation) {
	sync.mutex_lock(&s.mutex)
	assert(s.op == nil)
	s.op = op
	sync.mutex_unlock(&s.mutex)
	storage_wake(s)
}

storage_take :: proc(s: ^Storage) -> [dynamic]Storage_Result {
	sync.guard(&s.mutex)
	results := s.results
	s.results = nil
	return results
}

storage_destroy :: proc(s: ^Storage) {
	if s == nil {return}
	sync.mutex_lock(&s.mutex)
	s.stop = true
	sync.mutex_unlock(&s.mutex)
	storage_wake(s)
	thread.destroy(s.worker)
	for result in s.results {storage_result_destroy(result)}
	delete(s.results)
	disk_operation_destroy(s.op)
	delete(s.path)
	linux.close(s.wake)
	free(s)
}

Sock_Addr_Nl :: struct {
	family, pad: u16,
	pid, groups: u32,
}

storage_uevent_open :: proc() -> linux.Fd {
	NETLINK_KOBJECT_UEVENT :: linux.Protocol(15)
	fd, err := linux.socket(.NETLINK, .DGRAM, {.CLOEXEC, .NONBLOCK}, NETLINK_KOBJECT_UEVENT)
	if err != .NONE {return -1}
	addr := Sock_Addr_Nl {
		family = u16(linux.Address_Family.NETLINK),
		groups = 2,
	}
	if linux.Errno(-linux.syscall(linux.SYS_bind, uintptr(fd), uintptr(&addr), size_of(addr))) !=
	   .NONE {linux.close(fd); return -1}
	return fd
}

storage_worker :: proc(data: rawptr) {
	s := cast(^Storage)data
	context.allocator = s.allocator
	monitor_fd := storage_uevent_open()
	defer if monitor_fd >= 0 {linux.close(monitor_fd)}
	mounts_fd, mounts_err := linux.open("/proc/self/mounts", {.CLOEXEC})
	if mounts_err != .NONE {mounts_fd = -1}
	defer if mounts_fd >= 0 {linux.close(mounts_fd)}
	if monitor_fd < 0 || mounts_fd < 0 {fmt.eprintln("disk change notifications are unavailable")}

	disks: [dynamic]Disk
	defer disks_destroy(disks)
	call: Disk_Call
	defer {disk_operation_destroy(call.op); disk_call_destroy(&call)}
	reported_path: string
	defer delete(reported_path)
	last_space: Space_Info
	space_due: u64
	need_disks, need_space := true, true
	for {
		sync.mutex_lock(&s.mutex)
		stop, visible := s.stop, s.visible
		path := strings.clone(s.path, context.temp_allocator)
		need_disks = need_disks || s.refresh
		need_space = need_space || s.space_requested
		s.refresh, s.space_requested = false, false
		op := s.op
		s.op = nil
		sync.mutex_unlock(&s.mutex)
		if stop {disk_operation_destroy(op); return}
		if op != nil {assert(call.op == nil); disk_call_start(&call, op)}
		disks_changed := false
		if need_disks {
			next, error := disks_read()
			if error == "" {
				disks_destroy(disks)
				disks = next
				disks_changed = true
			} else {storage_publish(s, {kind = .Disks, error = strings.clone(error)})}
			need_disks = false
		}
		if visible && (need_space || sdl.GetTicks() >= space_due) {
			space := space_query(path)
			if path != reported_path || space != last_space {
				storage_publish(s, {kind = .Space, path = strings.clone(path), space = space})
				replace_owned(&reported_path, path)
				last_space = space
			}
			for &disk in disks {
				disk_space := space
				if disk.path !=
				   path {disk_space = disk.path != "" ? space_query(disk.path) : Space_Info{}}
				if disk_space != disk.space {disk.space = disk_space; disks_changed = true}
			}
			space_due = sdl.GetTicks() + 5000
			need_space = false
		}
		if disks_changed {
			copy: [dynamic]Disk
			for disk in disks {
				append(
					&copy,
					Disk {
						device = strings.clone(disk.device),
						label = strings.clone(disk.label),
						path = strings.clone(disk.path),
						space = disk.space,
					},
				)
			}
			storage_publish(s, {kind = .Disks, disks = copy})
		}
		if disk_call_poll(&call) {
			storage_publish(s, {kind = .Operation, op = call.op})
			call.op = nil
			disk_call_destroy(&call)
			need_disks, need_space = true, true
			continue
		}
		free_all(context.temp_allocator)
		fds := [4]linux.Poll_Fd {
			{fd = s.wake, events = {.IN}},
			{fd = monitor_fd, events = {.IN}},
			{fd = mounts_fd, events = {.PRI}},
			{fd = -1, events = {.IN}},
		}
		if call.bus != nil {
			fd: c.int
			if dbus_connection_get_unix_fd(call.bus, &fd) != 0 {fds[3].fd = linux.Fd(fd)}
		}
		deadline := visible ? space_due : max(u64)
		if call.op != nil {deadline = min(deadline, call.deadline)}
		wait: linux.Time_Spec
		timeout: ^linux.Time_Spec
		if deadline != max(u64) {
			now := sdl.GetTicks()
			wait = poll_timeout(deadline > now ? deadline - now : 0)
			timeout = &wait
		}
		_, err := linux.ppoll(fds[:], timeout, nil)
		if err == .EINTR {continue}
		if err != .NONE {fmt.eprintfln("cannot wait for disk changes: %v", err); return}
		if .IN in fds[0].revents {wake_drain(s.wake)}
		if .IN in fds[1].revents || .ERR in fds[1].revents {
			drain: [4096]u8
			for {
				n, recv_err := linux.recv(monitor_fd, drain[:], {})
				if recv_err != .NONE || n <= 0 {break}
			}
			need_disks, need_space = true, true
		}
		if .PRI in fds[2].revents {
			need_disks, need_space = true, true
			storage_publish(s, {kind = .Watch_Reset})
		}
	}
}

storage_apply :: proc(b: ^Browser, result: Storage_Result) -> bool {
	switch result.kind {
	case .Watch_Reset:
		watch_refresh(b.watch, reset = true)
		return false
	case .Progress:
		for &job in b.transfers {
			if job.op != result.files || sync.atomic_load(&job.op.cancel) {continue}
			changed :=
				job.progress.phase != result.progress.phase ||
				file_progress_percent(job.progress) != file_progress_percent(result.progress)
			job.progress = result.progress
			return changed
		}
		return false
	case .Files:
		return file_operation_apply(b, result.files)
	case .Space:
		if result.path != b.path || result.space == b.space {return false}
		b.space = result.space
	case .Disks:
		if result.error != "" {browser_message(b, result.error); return true}
		lost := false
		for place in b.places.entries {
			if place.device == "" || !path_contains(place.path, b.path) {continue}
			found := false
			for disk in result.disks {
				if disk.device == place.device && disk.path == place.path {found = true; break}
			}
			if !found {lost = true; break}
		}
		changed := places_disks(&b.places, result.disks[:])
		if changed && b.autoscroll.places {b.autoscroll.target = 0}
		if lost {
			if err := browser_navigate(b, "/");
			   err != nil {browser_message(b, fmt.tprintf("cannot read folder: %v", err))}
		}
		return changed || lost
	case .Operation:
		op := result.op
		if op != b.pending_disk {return false}
		b.pending_disk = nil
		if op.error != "" {
			verb := op.unmount ? "unmount" : "mount"
			browser_message(b, fmt.tprintf("cannot %s %s: %s", verb, op.device, op.error))
		} else if op.new_tab {
			if err := tab_open(b, op.mountpoint, activate = false);
			   err != nil {browser_message(b, fmt.tprintf("cannot read folder: %v", err))}
		} else if b.path == op.origin {
			target := op.mountpoint
			if op.unmount {target = "/"}
			if !op.unmount || path_contains(op.mountpoint, b.path) {
				if err := browser_navigate(b, target);
				   err != nil {browser_message(b, fmt.tprintf("cannot read folder: %v", err))}
			}
		}
	}
	return true
}

storage_poll :: proc(b: ^Browser) -> (changed: bool) {
	if b.storage == nil {return}
	results := storage_take(b.storage)
	defer delete(results)
	for result in results {
		changed = storage_apply(b, result) || changed
		storage_result_destroy(result)
	}
	return
}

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
