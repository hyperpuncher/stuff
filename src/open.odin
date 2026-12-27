#+build linux
package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import linux "core:sys/linux"
import sdl "vendor:sdl3"

file_open :: proc(b: ^Browser, path: string) {
	browser_message(b, "")
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	info: linux.Stat
	err := linux.stat(cpath, &info)
	if err != .NONE {
		browser_message(b, fmt.tprintf("cannot open %s: %v", os.base(path), err))
		return
	}
	if info.mode & linux.S_IFMT != linux.S_IFREG {
		browser_message(b, fmt.tprintf("cannot open %s: not a regular file", os.base(path)))
		return
	}

	if _, archive := archive_stem(os.base(path)); archive {
		parent, _ := os.split_path(path)
		archive_extract_start(b, path, parent)
		return
	}
	// gio honors Terminal=true and resolves the terminal through
	// xdg-terminal-exec, so terminal apps open in the chosen emulator.
	// xdg-open's generic path execs Exec directly instead.
	args := [?]cstring{"gio", "open", cpath, nil}
	process := sdl.CreateProcess(raw_data(args[:]), false)
	if process == nil {
		browser_message(
			b,
			fmt.tprintf("cannot open %s: %s", os.base(path), string(sdl.GetError())),
		)
		return
	}
	append(&b.opens, File_Open{process = process, path = strings.clone(path)})
}

// Poll only while launches are pending. Successful completion needs no redraw.
file_open_poll :: proc(b: ^Browser) -> (changed: bool) {
	#reverse for job, i in b.opens {
		exit_code: c.int
		sdl.ClearError()
		exited := sdl.WaitProcess(job.process, false, &exit_code)
		if !exited && string(sdl.GetError()) == "" {continue}
		if !exited {
			browser_message(
				b,
				fmt.tprintf("cannot check %s: %s", os.base(job.path), string(sdl.GetError())),
			)
			changed = true
		} else if exit_code != 0 {
			browser_message(
				b,
				fmt.tprintf(
					"cannot open %s: gio exited with code %d",
					os.base(job.path),
					exit_code,
				),
			)
			changed = true
		}
		sdl.DestroyProcess(job.process)
		delete(job.path)
		unordered_remove(&b.opens, i)
	}
	return
}

terminal_find :: proc() -> string {
	candidates := [?]string {
		os.get_env("TERMINAL", context.temp_allocator),
		"xdg-terminal-exec",
		"ghostty",
		"kitty",
		"alacritty",
		"foot",
		"wezterm",
		"gnome-terminal",
		"konsole",
		"xfce4-terminal",
		"xterm",
	}
	path_env := os.get_env("PATH", context.temp_allocator)
	for candidate in candidates {
		if candidate == "" {continue}
		if strings.contains_rune(candidate, '/') {
			if os.exists(candidate) {return candidate}
			continue
		}
		dirs := path_env
		for dir in strings.split_iterator(&dirs, ":") {
			if dir == "" {continue}
			full := fmt.tprintf("%s/%s", dir, candidate)
			if linux.access(strings.clone_to_cstring(full, context.temp_allocator), {.IXOTH}) ==
			   .NONE {
				return candidate
			}
		}
	}
	return ""
}

open_terminal :: proc(b: ^Browser, dir: string) {
	browser_message(b, "")
	term := terminal_find()
	if term == "" {browser_message(b, "no terminal emulator found"); return}
	args := [?]cstring{strings.clone_to_cstring(term, context.temp_allocator), nil}
	props := sdl.CreateProperties()
	defer sdl.DestroyProperties(props)
	_ = sdl.SetPointerProperty(props, sdl.PROP_PROCESS_CREATE_ARGS_POINTER, raw_data(args[:]))
	_ = sdl.SetStringProperty(
		props,
		sdl.PROP_PROCESS_CREATE_WORKING_DIRECTORY_STRING,
		strings.clone_to_cstring(dir, context.temp_allocator),
	)
	_ = sdl.SetBooleanProperty(props, sdl.PROP_PROCESS_CREATE_BACKGROUND_BOOLEAN, true)
	process := sdl.CreateProcessWithProperties(props)
	if process == nil {
		browser_message(b, fmt.tprintf("cannot open terminal: %s", string(sdl.GetError())))
		return
	}
	sdl.DestroyProcess(process)
}

file_open_destroy :: proc(b: ^Browser) {
	for job in b.opens {
		// Do not wait for or terminate an application when the browser closes.
		sdl.DestroyProcess(job.process)
		delete(job.path)
	}
	delete(b.opens)
}
