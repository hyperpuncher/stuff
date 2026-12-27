#+build linux
package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import linux "core:sys/linux"
import "core:thread"
import "core:time"
import sdl "vendor:sdl3"
import image "vendor:sdl3/image"

// Holds about 128 live 256 pixel textures before eviction.
PREVIEW_CACHE_BYTES :: 32 * 1024 * 1024
PREVIEW_CACHE_LIMIT :: 512
PREVIEW_PIXEL_LIMIT :: 16 * 1024 * 1024

Preview_Entry :: struct {
	texture:        ^sdl.Texture,
	stamp:          time.Time,
	size:           i64,
	id, used:       u64,
	edge, bytes:    int,
	pending, ready: bool,
}
Preview_Request :: struct {
	path: string,
	id:   u64,
	edge: int,
}
Preview_Result :: struct {
	request: Preview_Request,
	surface: ^sdl.Surface,
}
// Only the UI owns the cache and textures. Workers own queued paths and
// decoded surfaces until publication. Every result keeps its request identity.
Preview_Service :: struct {
	mutex:         sync.Mutex,
	changed:       sync.Cond,
	workers:       [4]^thread.Thread,
	active_pixels: i64,
	allocator:     mem.Allocator,
	event:         sdl.EventType,
	stop:          bool,
	queue:         [dynamic]Preview_Request,
	results:       [dynamic]Preview_Result,
	cache:         map[string]Preview_Entry,
	clock, serial: u64,
	bytes:         int,
	disk_root:     string,
	disk_prefix:   string,
}

preview_read_exact :: proc(fd: linux.Fd, size: i64) -> ([]u8, bool) {
	data := make([]u8, int(size))
	for offset := 0; offset < len(data); {
		n, read_err := linux.read(fd, data[offset:])
		if read_err == .EINTR {continue}
		if read_err != .NONE || n <= 0 {delete(data); return nil, false}
		offset += n
	}
	return data, true
}

preview_decode :: proc(request: Preview_Request, service: ^Preview_Service = nil) -> ^sdl.Surface {
	path := strings.clone_to_cstring(request.path, context.temp_allocator)
	fd, err := linux.open(path, {.CLOEXEC, .NONBLOCK, .NOFOLLOW})
	if err != .NONE {return nil}
	defer linux.close(fd)
	stat: linux.Stat
	if linux.fstat(fd, &stat) != .NONE ||
	   !linux.S_ISREG(stat.mode) ||
	   stat.size <= 0 ||
	   stat.size > PREVIEW_FILE_LIMIT {return nil}
	data, ok := preview_read_exact(fd, i64(stat.size))
	if !ok {return nil}
	defer delete(data)
	io := sdl.IOFromConstMem(raw_data(data), uint(len(data)))
	if io == nil {return nil}
	defer sdl.CloseIO(io)
	if strings.equal_fold(os.ext(request.path), ".svg") {
		edge := max(1, request.edge)
		return image.LoadSizedSVG_IO(io, c.int(edge), c.int(edge))
	}
	if service != nil {
		sync.mutex_lock(&service.mutex)
		for !service.stop && service.active_pixels >= PREVIEW_PIXEL_LIMIT {
			sync.cond_wait(&service.changed, &service.mutex)
		}
		if service.stop {sync.mutex_unlock(&service.mutex); return nil}
		sync.mutex_unlock(&service.mutex)
	}
	decoded := image.Load_IO(io, false)
	if decoded == nil {return nil}
	defer sdl.DestroySurface(decoded)
	if decoded.w <= 0 ||
	   decoded.h <= 0 ||
	   i64(decoded.w) * i64(decoded.h) > PREVIEW_PIXEL_LIMIT {return nil}
	rgba := decoded
	converted := false
	if decoded.format != .RGBA32 {
		rgba = sdl.ConvertSurface(decoded, .RGBA32)
		if rgba == nil {return nil}
		converted = true
	}
	defer if converted {sdl.DestroySurface(rgba)}
	return preview_scale(cast([^]u8)rgba.pixels, rgba.w, rgba.h, rgba.pitch, request.edge)
}

SRGB_TO_LINEAR: [256]f32
LINEAR_TO_SRGB: [4096]u8

@(init)
preview_init_srgb_luts :: proc "contextless" () {
	for i in 0 ..< 256 {
		c := f32(i) / 255.0
		SRGB_TO_LINEAR[i] = c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4)
	}
	for i in 0 ..< len(LINEAR_TO_SRGB) {
		c := f32(i) / f32(len(LINEAR_TO_SRGB) - 1)
		s := c <= 0.0031308 ? c * 12.92 : 1.055 * math.pow(c, 1.0 / 2.4) - 0.055
		LINEAR_TO_SRGB[i] = u8(math.round(clamp(s, 0, 1) * 255.0))
	}
}

linear_to_srgb :: #force_inline proc(c: f32) -> u8 {
	return LINEAR_TO_SRGB[int(math.round(clamp(c, 0, 1) * f32(len(LINEAR_TO_SRGB) - 1)))]
}

preview_scale :: proc(pixels: [^]u8, width, height, pitch: c.int, edge: int) -> ^sdl.Surface {
	ratio := min(1, f64(edge) / f64(max(width, height)))
	output := sdl.CreateSurface(
		max(1, i32(math.round(f64(width) * ratio))),
		max(1, i32(math.round(f64(height) * ratio))),
		.RGBA32,
	)
	if output == nil {return nil}
	target := cast([^]u8)output.pixels
	if output.w == width && output.h == height {
		row_bytes := int(width) * 4
		for y in 0 ..< int(height) {copy(target[y * int(output.pitch):][:row_bytes], pixels[y * int(pitch):][:row_bytes])}
		return output
	}
	sx_scale := f32(width) / f32(output.w)
	sy_scale := f32(height) / f32(output.h)
	// Area-average in linear light with alpha weighting to prevent aliasing and dark fringes.
	for oy in 0 ..< int(output.h) {
		y0 := f32(oy) * sy_scale
		y1 := f32(oy + 1) * sy_scale
		iy0, iy1 := int(math.floor(y0)), min(int(height), int(math.ceil(y1)))
		dst_row := target[oy * int(output.pitch):]
		for ox in 0 ..< int(output.w) {
			x0 := f32(ox) * sx_scale
			x1 := f32(ox + 1) * sx_scale
			ix0, ix1 := int(math.floor(x0)), min(int(width), int(math.ceil(x1)))
			sum_w, sum_a, sum_r, sum_g, sum_b: f32
			for sy in iy0 ..< iy1 {
				wy := min(y1, f32(sy + 1)) - max(y0, f32(sy))
				src_row := pixels[sy * int(pitch):]
				for sx in ix0 ..< ix1 {
					wx := min(x1, f32(sx + 1)) - max(x0, f32(sx))
					w := wx * wy
					px := sx * 4
					a := f32(src_row[px + 3]) * (1.0 / 255.0)
					aw := a * w
					sum_w += w
					sum_a += aw
					sum_r += SRGB_TO_LINEAR[src_row[px + 0]] * aw
					sum_g += SRGB_TO_LINEAR[src_row[px + 1]] * aw
					sum_b += SRGB_TO_LINEAR[src_row[px + 2]] * aw
				}
			}
			dp := ox * 4
			if sum_a > 0 {
				inv_a := 1.0 / sum_a
				dst_row[dp + 0] = linear_to_srgb(sum_r * inv_a)
				dst_row[dp + 1] = linear_to_srgb(sum_g * inv_a)
				dst_row[dp + 2] = linear_to_srgb(sum_b * inv_a)
				dst_row[dp + 3] = u8(math.round(clamp(sum_a / sum_w, 0, 1) * 255.0))
			} else {
				dst_row[dp + 0], dst_row[dp + 1], dst_row[dp + 2], dst_row[dp + 3] = 0, 0, 0, 0
			}
		}
	}
	return output
}

preview_fit :: proc(surface: ^sdl.Surface, edge: int) -> ^sdl.Surface {
	if max(surface.w, surface.h) <= i32(edge) {return surface}
	result := preview_scale(cast([^]u8)surface.pixels, surface.w, surface.h, surface.pitch, edge)
	sdl.DestroySurface(surface)
	return result
}

preview_start :: proc(workers := 0, cache_root := "") -> ^Preview_Service {
	if cache_root != "" {preview_cache_prepare(cache_root)}
	event := sdl.RegisterEvents(1)
	if event == 0 {return nil}
	s := new(Preview_Service)
	s.event, s.allocator = sdl.EventType(event), context.allocator
	s.disk_root = strings.clone(cache_root)
	if cache_root != "" {s.disk_prefix = fmt.aprintf("%s/", cache_root)}
	count := clamp(workers > 0 ? workers : os.get_processor_core_count(), 1, len(s.workers))
	for i in 0 ..< count {
		s.workers[i] = thread.create_and_start_with_poly_data(
			s,
			preview_worker,
			name = "stuff-preview",
		)
		if s.workers[i] == nil {preview_destroy(s); return nil}
	}
	return s
}

preview_forget :: proc(s: ^Preview_Service, path: string) {
	key, entry := delete_key(&s.cache, path)
	if entry.texture != nil {sdl.DestroyTexture(entry.texture)}
	s.bytes -= entry.bytes
	delete(key)
}

preview_destroy :: proc(s: ^Preview_Service) {
	if s == nil {return}
	sync.mutex_lock(&s.mutex)
	s.stop = true
	sync.cond_broadcast(&s.changed)
	sync.mutex_unlock(&s.mutex)
	for worker in s.workers {if worker != nil {thread.destroy(worker)}}
	for request in s.queue {delete(request.path)}
	for result in s.results {delete(result.request.path); if result.surface != nil {sdl.DestroySurface(result.surface)}}
	delete(s.queue); delete(s.results)
	for path in s.cache {preview_forget(s, path)}
	delete(s.cache)
	delete(s.disk_root)
	delete(s.disk_prefix)
	free(s)
}

preview_invalidate :: proc(s: ^Preview_Service, paths: []string) {
	if s == nil {return}
	for path in s.cache {if size_path_changed(path, paths) {preview_forget(s, path)}}
}

preview_evict :: proc(s: ^Preview_Service, keep: string = "") -> bool {
	oldest: string
	age := ~u64(0)
	for path, entry in s.cache {
		if entry.used != s.clock &&
		   path != keep &&
		   entry.used < age {oldest, age = path, entry.used}
	}
	if oldest == "" {return false}
	preview_forget(s, oldest)
	return true
}

preview_prepare :: proc(s: ^Preview_Service, b: ^Browser, g: Geometry) {
	if s == nil {return}
	s.clock += 1
	stride := max(1, g.stride)
	visible_first := view_first(g, b.first, len(b.visible))
	visible_last := min(visible_first + g.rows + stride, len(b.visible))
	edge := clamp(int(math.ceil(THUMBNAIL_LOGICAL * g.scale)), THUMBNAIL_LOGICAL, THUMBNAIL_PIXELS)
	first := b.icons ? max(0, visible_first - 2 * stride) : 0
	last := b.icons ? min(visible_last + 2 * stride, len(b.visible)) : 0
	// Pin the visible and preload rows before any eviction, including after sorting.
	for i in first ..< last {
		entry := b.entries[b.visible[i]]
		if cached, exists := &s.cache[entry.fullpath]; exists {
			if !preview_supported(entry) ||
			   cached.size != entry.size ||
			   cached.stamp != entry.modification_time {
				preview_forget(s, entry.fullpath)
			} else {
				cached.used = s.clock
				if cached.edge < edge && (!cached.ready || cached.texture != nil) {
					// Keep good pixels while the denser replacement loads.
					s.serial += 1
					cached.id, cached.edge = s.serial, edge
					cached.pending, cached.ready = false, false
				}
			}
		}
	}
	// Rebuild the bounded queue in view order. Claimed requests stay pending.
	// This also frees queue slots held by old preload jobs after a scroll.
	sync.guard(&s.mutex)
	for request in s.queue {
		if cached, exists := &s.cache[request.path]; exists && cached.id == request.id {
			cached.pending = false
		}
		delete(request.path)
	}
	clear(&s.queue)
	if b.icons {
		for band in ([3][2]int{{visible_first, visible_last}, {visible_last, last}, {first, visible_first}}) {
			for i in band[0] ..< band[1] {
				entry := b.entries[b.visible[i]]
				if !preview_supported(entry) {continue}
				if _, exists := s.cache[entry.fullpath]; !exists {
					for len(s.cache) >= PREVIEW_CACHE_LIMIT {if !preview_evict(s) {break}}
					if len(s.cache) >= PREVIEW_CACHE_LIMIT {continue}
					s.serial += 1
					s.cache[strings.clone(entry.fullpath)] = {
						id    = s.serial,
						used  = s.clock,
						size  = entry.size,
						stamp = entry.modification_time,
						edge  = edge,
					}
				}
				cached := &s.cache[entry.fullpath]
				if cached.ready || cached.pending {continue}
				// Every visible item must be queued; preload stays bounded.
				if len(s.queue) < max(64, g.rows + g.stride) {
					append(
						&s.queue,
						Preview_Request{strings.clone(entry.fullpath), cached.id, edge},
					)
					cached.pending = true
				}
			}
		}
	}
	if len(s.queue) > 0 {sync.cond_broadcast(&s.changed)}
}

preview_texture :: proc(s: ^Preview_Service, path: string) -> ^sdl.Texture {
	if s == nil {return nil}
	return s.cache[path].texture
}

preview_pending :: proc(s: ^Preview_Service) -> bool {
	if s == nil {return false}
	sync.guard(&s.mutex)
	return len(s.results) > 0
}

preview_poll :: proc(s: ^Preview_Service, renderer: ^sdl.Renderer) -> bool {
	if s == nil {return false}
	changed := false
	// Bound texture uploads per frame; drain stale or empty results without waiting.
	for uploads := 0; uploads < 2; {
		sync.mutex_lock(&s.mutex)
		if len(s.results) == 0 {sync.mutex_unlock(&s.mutex); break}
		result := s.results[0]
		ordered_remove(&s.results, 0)
		sync.cond_broadcast(&s.changed)
		sync.mutex_unlock(&s.mutex)
		defer delete(result.request.path)
		defer if result.surface != nil {sdl.DestroySurface(result.surface)}
		cached, exists := &s.cache[result.request.path]
		if !exists || cached.id != result.request.id {continue}
		cached.pending, cached.ready = false, true
		changed = true
		if result.surface == nil {continue}
		bytes := int(result.surface.w) * int(result.surface.h) * 4
		for s.bytes - cached.bytes + bytes >
		    PREVIEW_CACHE_BYTES {if !preview_evict(s, result.request.path) {break}}
		if s.bytes - cached.bytes + bytes > PREVIEW_CACHE_BYTES {continue}
		texture := sdl.CreateTextureFromSurface(renderer, result.surface)
		if texture == nil {continue}
		_ = sdl.SetTextureScaleMode(texture, .LINEAR)
		if cached.texture != nil {sdl.DestroyTexture(cached.texture)}
		s.bytes += bytes - cached.bytes
		cached.texture, cached.bytes = texture, bytes
		uploads += 1
	}
	return changed
}

preview_worker :: proc(s: ^Preview_Service) {
	context.allocator = s.allocator
	// Decoding competes with the ui for the same cores; scans already yield.
	if priority, err := linux.getpriority(.PROCESS, 0); err == .NONE && priority < 10 {
		_ = linux.setpriority(.PROCESS, 0, 10)
	}
	for {
		sync.mutex_lock(&s.mutex)
		for !s.stop && len(s.queue) == 0 {sync.cond_wait(&s.changed, &s.mutex)}
		if s.stop {sync.mutex_unlock(&s.mutex); return}
		request := s.queue[0]
		ordered_remove(&s.queue, 0)
		sync.mutex_unlock(&s.mutex)
		surface := preview_thumbnail(s, request)
		free_all(context.temp_allocator)
		sync.mutex_lock(&s.mutex)
		for !s.stop && len(s.results) >= 4 {sync.cond_wait(&s.changed, &s.mutex)}
		if s.stop {
			sync.mutex_unlock(&s.mutex)
			delete(request.path)
			if surface != nil {sdl.DestroySurface(surface)}
			return
		}
		wake := len(s.results) == 0
		append(&s.results, Preview_Result{request, surface})
		sync.mutex_unlock(&s.mutex)
		if wake {
			notify_ui(s.event, "preview")
		}
	}
}
