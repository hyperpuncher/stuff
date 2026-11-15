package main

import "core:os"
import sdl "vendor:sdl3"

SIZE_CACHE_LIMIT :: 4096

// Completed totals are trusted for this long; watch invalidation and tab
// activation refresh them sooner when the folder itself changed.
SIZE_RECHECK_MS :: 60_000

Size_State :: enum {
	Pending,
	Known,
	Failed,
}

Size_Entry :: struct {
	state:     Size_State,
	bytes:     i64,
	request:   u64,
	used:      u64,
	completed: u64, // Ticks when the last full scan finished; zero never.
}

// Recheck old totals only when a tab becomes active. The request pass keeps
// matching scans, even if a slow scan still has an old cached value.
size_refresh_stale :: proc(b: ^Browser) {
	now := sdl.GetTicks()
	for _, &cached in b.sizes {
		if cached.state == .Pending ||
		   cached.completed != 0 && now < cached.completed + SIZE_RECHECK_MS {continue}
		cached.request = 0
	}
}

// Bound session history without evicting the current preload range.
size_cache_prune :: proc(b: ^Browser) {
	for len(b.sizes) > SIZE_CACHE_LIMIT {
		oldest := ""
		used := b.size_clock
		for path, cached in b.sizes {
			if cached.used < used {oldest, used = path, cached.used}
		}
		if oldest == "" {break}
		delete_key(&b.sizes, oldest)
		delete(oldest)
	}
}

size_value :: proc(b: ^Browser, entry: os.File_Info) -> i64 {
	if entry.type == .Regular {return max(0, entry.size)}
	if entry.type == .Directory {
		if cached, ok := b.sizes[entry.fullpath];
		   ok && cached.state == .Known {return cached.bytes}
	}
	return -1
}

size_cache_invalidate :: proc(b: ^Browser, path: string, descendants := true) {
	if path == "" {return}
	for cached_path in b.sizes {
		if !path_contains(cached_path, path) &&
		   !(descendants && path_contains(path, cached_path)) {continue}
		delete_key(&b.sizes, cached_path)
		delete(cached_path)
	}
}

size_cache_destroy :: proc(b: ^Browser) {
	for path in b.sizes {delete(path)}
	delete(b.sizes)
}
