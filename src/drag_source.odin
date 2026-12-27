#+build linux
package main

import "base:runtime"
import "core:math"
import "core:mem"
import "core:sync"
import linux "core:sys/linux"
import "core:thread"
import sdl "vendor:sdl3"

// Only source callbacks run on this queue. SDL can read a drop synchronously
// on the UI thread while this worker answers the source's send request.
Drag_Source :: struct {
	display, object, queue: ^WL_Object,
	payload:                string,
	allocator:              mem.Allocator,
	event:                  sdl.EventType,
	worker:                 ^thread.Thread,
	jobs:                   [dynamic]^Drag_IO,
	stop, done:             bool, // Atomic. Main joins before freeing the snapshot.
}

drag_source_done :: proc "c" (data: rawptr, source: ^WL_Object) {
	state := cast(^Drag_Source)data
	sync.atomic_store(&state.stop, true)
}

drag_source_send :: proc "c" (data: rawptr, object: ^WL_Object, mime: cstring, fd: i32) {
	source := cast(^Drag_Source)data
	context = runtime.default_context()
	context.allocator = source.allocator
	if string(mime) != FILE_URI_MIME {linux.close(linux.Fd(fd)); return}
	_ = drag_io_start(&source.jobs, linux.Fd(fd), source.payload)
}
DRAG_SOURCE_LISTENER := [6]rawptr {
	rawptr(wl_ignore),
	rawptr(drag_source_send),
	rawptr(drag_source_done),
	rawptr(wl_ignore),
	rawptr(drag_source_done),
	rawptr(wl_ignore),
}

drag_source_begin :: proc(d: ^File_Drag) -> ^Drag_Source {
	source := new(Drag_Source)
	source.display, source.allocator, source.event = d.display, d.allocator, d.event
	source.payload = file_uri_list(d.paths[:])
	source.queue = wl_display_create_queue(d.display)
	source.object = wl_source_new(d.manager)
	wl_proxy_set_queue(source.object, source.queue)
	assert(wl_proxy_add_listener(source.object, &DRAG_SOURCE_LISTENER, source) == 0)
	_ = wl_proxy_marshal_flags(source.object, 0, nil, 3, 0, cstring(FILE_URI_MIME))
	_ = wl_proxy_marshal_flags(source.object, 2, nil, 3, 0, u32(3)) // Copy or move.
	drag_icon_create(d)
	_ = wl_proxy_marshal_flags(
		d.device,
		0,
		nil,
		3,
		0,
		source.object,
		d.surface,
		d.icon_surface,
		d.serial,
	)
	if d.icon_surface != nil {_ = wl_proxy_marshal_flags(d.icon_surface, 6, nil, 3, 0)}
	_ = wl_display_flush(d.display)
	source.worker = thread.create_and_start_with_data(
		source,
		drag_source_worker,
		name = "stuff-drag",
	)
	if source.worker == nil {
		wl_request_destroy(source.object, 1)
		wl_event_queue_destroy(source.queue)
		delete(source.payload)
		free(source)
		drag_icon_destroy(d)
		return nil
	}
	return source
}

drag_source_worker :: proc(data: rawptr) {
	source := cast(^Drag_Source)data
	context.allocator = source.allocator
	defer {
		for job in source.jobs {drag_io_destroy(job)}
		delete(source.jobs)
		wl_request_destroy(source.object, 1)
		wl_event_queue_destroy(source.queue)
		_ = wl_display_flush(source.display)
		sync.atomic_store(&source.done, true)
		event := sdl.Event {
			type = source.event,
		}
		_ = sdl.PushEvent(&event)
	}
	for !sync.atomic_load(&source.stop) {
		timeout := linux.Time_Spec {
			time_nsec = 100_000_000,
		}
		if wl_display_dispatch_queue_timeout(source.display, source.queue, &timeout) < 0 {return}
	}
}

drag_source_destroy :: proc(source: ^Drag_Source) {
	if source == nil {return}
	sync.atomic_store(&source.stop, true)
	thread.destroy(source.worker)
	delete(source.payload)
	free(source)
}

Drag_IO :: struct {
	fd:     linux.Fd,
	data:   string, // Borrowed from the source, which joins all writers before freeing it.
	cancel: bool, // Atomic. The worker owns the fd until it exits.
	worker: ^thread.Thread,
}

drag_io_start :: proc(jobs: ^[dynamic]^Drag_IO, fd: linux.Fd, payload: string) -> bool {
	flags, err := linux.fcntl_getfl(fd, .GETFL)
	if err == .NONE {err = linux.fcntl_setfl(fd, .SETFL, flags | {.NONBLOCK})}
	if err != .NONE {linux.close(fd); return false}
	job := new(Drag_IO)
	job.fd, job.data = fd, payload
	job.worker = thread.create_and_start_with_data(job, drag_io_worker, name = "stuff-drag-io")
	if job.worker == nil {linux.close(fd); free(job); return false}
	append(jobs, job)
	return true
}

drag_io_destroy :: proc(job: ^Drag_IO) {
	sync.atomic_store(&job.cancel, true)
	thread.destroy(job.worker)
	free(job)
}

drag_io_worker :: proc(data: rawptr) {
	job := cast(^Drag_IO)data
	defer linux.close(job.fd)
	// Only this short-lived worker blocks SIGPIPE from cancelled receivers.
	signals: linux.Sig_Set
	signals[0] = 1 << (u32(linux.Signal.SIGPIPE) - 1)
	if linux.rt_sigprocmask(.SIG_BLOCK, &signals, nil) != .NONE {return}
	offset := 0
	for !sync.atomic_load(&job.cancel) && offset < len(job.data) {
		n, err := linux.write(job.fd, transmute([]u8)job.data[offset:])
		if err == .NONE {offset += n; continue}
		if err == .EINTR {continue}
		if err != .EAGAIN {return}
		fds := [1]linux.Poll_Fd{{fd = job.fd, events = {.OUT}}}
		_, wait_err := linux.poll(fds[:], 100)
		if wait_err != .NONE && wait_err != .EINTR {return}
	}
}

// The drag icon is a separate core Wayland surface, not another SDL window.
// Its pixels use the existing embedded Lucide icons and current theme color.
DRAG_SHM_LISTENER := [1]rawptr{rawptr(wl_ignore)}
DRAG_ICON_SURFACE_LISTENER := [2]rawptr{rawptr(wl_ignore), rawptr(wl_ignore)}
DRAG_ICON_BUFFER_LISTENER := [1]rawptr{rawptr(wl_ignore)}

drag_icon_create :: proc(d: ^File_Drag) {
	if d.compositor == nil || d.shm == nil {return}
	scale := max(1, i32(math.ceil(sdl.GetWindowPixelDensity(d.window))))
	size := 24 * scale
	length := size * size * 4
	fd, err := linux.memfd_create("stuff-drag-icon", {.CLOEXEC})
	if err != .NONE {return}
	defer linux.close(fd)
	if linux.ftruncate(fd, i64(length)) != .NONE {return}
	pixels, map_err := linux.mmap(0, uint(length), {.READ, .WRITE}, {.SHARED}, fd)
	if map_err != .NONE {return}
	defer linux.munmap(pixels, uint(length))
	target := sdl.CreateSurfaceFrom(size, size, .ARGB8888, pixels, size * 4)
	if target == nil {return}
	defer sdl.DestroySurface(target)
	icon := icon_surface(d.icon_kind, size)
	if icon == nil {return}
	defer sdl.DestroySurface(icon)
	sdl_check(
		sdl.SetSurfaceColorMod(icon, u8(theme.text[0]), u8(theme.text[1]), u8(theme.text[2])),
	)
	sdl_check(sdl.SetSurfaceBlendMode(icon, sdl.BLENDMODE_BLEND))
	sdl_check(sdl.BlitSurface(icon, nil, target, nil))
	pool := wl_proxy_marshal_flags(d.shm, 0, &wl_shm_pool_interface, 1, 0, rawptr(nil), fd, length)
	d.icon_buffer = wl_proxy_marshal_flags(
		pool,
		0,
		&wl_buffer_interface,
		1,
		0,
		rawptr(nil),
		i32(0),
		size,
		size,
		size * 4,
		u32(0),
	) // ARGB8888
	assert(wl_proxy_add_listener(d.icon_buffer, &DRAG_ICON_BUFFER_LISTENER, nil) == 0)
	wl_request_destroy(pool, 1)
	d.icon_surface = wl_proxy_marshal_flags(
		d.compositor,
		0,
		&wl_surface_interface,
		3,
		0,
		rawptr(nil),
	)
	assert(wl_proxy_add_listener(d.icon_surface, &DRAG_ICON_SURFACE_LISTENER, nil) == 0)
	_ = wl_proxy_marshal_flags(d.icon_surface, 8, nil, 3, 0, scale)
	_ = wl_proxy_marshal_flags(d.icon_surface, 1, nil, 3, 0, d.icon_buffer, i32(0), i32(0))
	_ = wl_proxy_marshal_flags(d.icon_surface, 2, nil, 3, 0, i32(0), i32(0), i32(24), i32(24))
}

drag_icon_destroy :: proc(d: ^File_Drag) {
	wl_request_destroy(d.icon_surface, 0)
	wl_request_destroy(d.icon_buffer, 0)
	d.icon_surface, d.icon_buffer = nil, nil
}
