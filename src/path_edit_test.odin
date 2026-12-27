#+build linux
package main

import clay "../vendor/clay"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import text_edit "core:text/edit"
import "core:time"
import sdl "vendor:sdl3"

@(test)
path_editor_navigation_clipboard_and_cancel :: proc(t: ^testing.T) {
	if !sdl.Init({.VIDEO}) {testing.fail_now(t, string(sdl.GetError()))}
	defer sdl.Quit()
	root, err := os.make_directory_temp("/tmp", "stuff-path-edit-", context.allocator)
	if err != nil {testing.fail_now(t, "cannot create path fixture")}
	defer delete(root)
	defer os.remove_all(root)
	child := fmt.aprintf("%s/folder space 雪", root)
	defer delete(child)
	testing.expect(t, os.make_directory(child) == nil)
	b: Browser
	defer browser_destroy(&b)
	testing.expect(t, browser_load(&b, root) == nil)
	g, running := geometry(960, 640, 1), true
	event := sdl.Event {
		key = {type = .KEY_DOWN, key = sdl.K_L, mod = sdl.KMOD_CTRL},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect(t, b.header.edit.active)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), root)
	testing.expect_value(t, b.header.edit.text.selection, [2]int{len(root), 0})
	text_edit.perform_command(&b.header.edit.text, .End)
	event = {
		text = {type = .TEXT_INPUT, text = "/folder space 雪"},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, b.path, root) // Typing must not navigate yet.
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), child)
	event = {
		key = {type = .KEY_DOWN, key = sdl.K_L, mod = sdl.KMOD_CTRL},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), child)
	testing.expect_value(t, b.header.edit.text.selection, [2]int{len(child), 0})
	event = {
		key = {type = .KEY_DOWN, key = sdl.K_RETURN},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, b.path, child)
	testing.expect(t, !b.header.edit.active)
	testing.expect_value(t, len(b.back), 1)
	event.key = {
		type = .KEY_DOWN,
		key  = sdl.K_L,
		mod  = sdl.KMOD_CTRL,
	}
	_ = handle_event(&b, &event, g, &running)
	event.key.key = sdl.K_A
	_ = handle_event(&b, &event, g, &running)
	event = {
		text = {type = .TEXT_INPUT, text = "missing"},
	}
	_ = handle_event(&b, &event, g, &running)
	event = {
		key = {type = .KEY_DOWN, key = sdl.K_RETURN},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, b.path, child)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "missing")
	testing.expect(t, b.header.edit.active && b.status_error != "")
	event.key.key = sdl.K_ESCAPE
	_ = handle_event(&b, &event, g, &running)
	testing.expect(t, !b.header.edit.active)
	testing.expect_value(t, b.path, child)
	// Text clipboard shortcuts operate on the selected path, not the file list.
	event.key = {
		type = .KEY_DOWN,
		key  = sdl.K_L,
		mod  = sdl.KMOD_CTRL,
	}
	_ = handle_event(&b, &event, g, &running)
	event.key.key = sdl.K_A
	_ = handle_event(&b, &event, g, &running)
	event.key.key = sdl.K_X
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "")
	event.key.key, event.key.mod = sdl.K_INSERT, sdl.KMOD_SHIFT
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), child)
	// Reject clipboard line breaks before core can delete the current selection.
	event.key.key, event.key.mod = sdl.K_A, sdl.KMOD_CTRL
	_ = handle_event(&b, &event, g, &running)
	sdl_check(sdl.SetClipboardText("bad\npath"))
	event.key.key = sdl.K_V
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), child)
	testing.expect(t, b.status_error != "")
	event.key = {
		type = .KEY_DOWN,
		key  = sdl.K_RETURN,
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect(t, !b.header.edit.active)
	testing.expect_value(t, b.path, child)
	path_edit_start(&b)
	text_edit.perform_command(&b.header.edit.text, .End)
	path_edit_replace(&b, "/.")
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, b.path, child)
	testing.expect_value(t, len(b.back), 1) // An alias of the current folder adds no history entry.
}

@(test)
path_editor_preserves_graphemes_and_blocks_file_actions :: proc(t: ^testing.T) {
	b: Browser
	defer browser_destroy(&b)
	b.path = strings.clone("/test")
	b.entries = make([]os.File_Info, 1)
	b.entries[0] = {
		name = "keep",
		type = .Directory,
	}
	browser_filter(&b)
	b.places.focused = true
	g, running := geometry(960, 640, 1), true
	event := sdl.Event {
		key = {type = .KEY_DOWN, key = sdl.K_L, mod = sdl.KMOD_CTRL},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect(t, b.header.edit.active && !b.places.focused)
	text_edit.perform_command(&b.header.edit.text, .Select_All)
	event = {
		text = {type = .TEXT_INPUT, text = "a\u0301👩‍💻雪"},
	}
	_ = handle_event(&b, &event, g, &running)
	event = {
		key = {type = .KEY_DOWN, key = sdl.K_BACKSPACE},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "a\u0301👩‍💻")
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "a\u0301")
	event.key.key = sdl.K_LEFT
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, b.header.edit.text.selection[0], 0)
	event.key.key, event.key.mod = sdl.K_RIGHT, sdl.KMOD_SHIFT
	_ = handle_event(&b, &event, g, &running)
	event.key.key, event.key.mod = sdl.K_DELETE, {}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "")
	testing.expect(t, len(b.transfers) == 0)
	testing.expect_value(t, len(b.marks), 1)
	path_edit_replace(&b, "bad\npath")
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "")
	event = {
		edit = {type = .TEXT_EDITING, text = "雪"},
	}
	_ = handle_event(&b, &event, g, &running)
	event = {
		key = {type = .KEY_DOWN, key = sdl.K_RETURN},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect(t, b.header.edit.active)
	testing.expect_value(t, b.path, "/test")
	event = {
		text = {type = .TEXT_INPUT, text = "雪"},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), "雪")
	testing.expect_value(t, b.header.edit.composition, "")
}

verify_path_editor_rendering :: proc(t: ^testing.T, p: ^Painter) {
	b: Browser
	defer browser_destroy(&b)
	b.path = strings.repeat("/long folder 雪", 30)
	g := geometry(960, 640, 1)
	path_edit_start(&b)
	commands := layout(&b, g, p)
	entry := clay.GetElementData(clay.ID("path-edit"))
	testing.expect(t, entry.found)
	testing.expect_value(t, entry.boundingBox.x, entry.boundingBox.y - g.tabs)
	testing.expect_value(
		t,
		g.width - entry.boundingBox.x - entry.boundingBox.width,
		entry.boundingBox.y - g.tabs,
	)
	testing.expect(t, b.header.edit.offset > 0)
	paint(p, commands, 960, 640)
	// A pointer drag selects text in the field without changing file selection.
	path_edit_click(&b.header.edit, g, entry.boundingBox.x + 10, false)
	anchor := b.header.edit.text.selection[1]
	b.header.edit.dragging = true
	event := sdl.Event {
		motion = {
			type = .MOUSE_MOTION,
			x = entry.boundingBox.x + entry.boundingBox.width - 10,
			y = (g.tabs + g.header) / 2,
		},
	}
	running := true
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, b.header.edit.text.selection[1], anchor)
	testing.expect(t, b.header.edit.text.selection[0] > anchor)
	testing.expect_value(t, pointer_cursor(&b, g), sdl.SystemCursor.TEXT)
	paint(p, layout(&b, g, p), 960, 640)
	window := sdl.GetRenderWindow(p.renderer)
	sdl_check(sdl.StartTextInput(window))
	path_edit_ime_area(&b.header.edit, g, window)
	sdl_check(sdl.StopTextInput(window))
	b.header.edit.text.selection[0], b.header.edit.text.selection[1] =
		len(strings.to_string(b.header.edit.buffer)), len(strings.to_string(b.header.edit.buffer))
	_ = layout(&b, g, p)
	caret := clay.GetElementData(clay.ID("path-edit-caret"))
	testing.expect(
		t,
		caret.found &&
		caret.boundingBox.x >= entry.boundingBox.x &&
		caret.boundingBox.x < entry.boundingBox.x + entry.boundingBox.width,
	)

	path_edit_start(&b)
	text_edit.perform_command(&b.header.edit.text, .Select_All)
	path_edit_replace(&b, "/home/user")
	origin: clay.BoundingBox
	for cursor in 0 ..= len(strings.to_string(b.header.edit.buffer)) {
		b.header.edit.text.selection[0], b.header.edit.text.selection[1] = cursor, cursor
		line_commands := layout(&b, g, p)
		text := clay.GetElementData(clay.ID("path-edit-text"))
		testing.expect(t, text.found)
		if cursor == 0 {origin = text.boundingBox}
		testing.expect_value(t, text.boundingBox, origin)
		whole_lines := 0
		for i in 0 ..< line_commands.length {
			cmd := line_commands.internalArray[i]
			if cmd.commandType != .Text {continue}
			contents := cmd.renderData.text.stringContents
			if string(contents.chars[:contents.length]) ==
			   strings.to_string(b.header.edit.buffer) {whole_lines += 1}
		}
		testing.expect_value(t, whole_lines, 1)
		paint(p, line_commands, 960, 640)
	}
	b.header.edit.text.selection[1] = 0
	_ = layout(&b, g, p)
	testing.expect_value(t, clay.GetElementData(clay.ID("path-edit-text")).boundingBox, origin)

	// Long filenames in a rename dialog must stay clipped inside the input box.
	path_edit_end(&b.header.edit)
	b.header.edit.mode, b.header.edit.active = .Rename, true
	b.header.edit.source = strings.clone("/tmp/long.iso")
	path_edit_init(&b, "ru-ru_windows_11_business_editions_version_26h2_x64_dvd_cb9071cc.iso")
	b.header.edit.text.selection = {64, 0}
	dialog_cmds := layout(&b, g, p)
	dialog_box := clay.GetElementData(clay.ID("file-dialog")).boundingBox
	clip_box := clay.GetElementData(clay.ID("path-edit-clip")).boundingBox
	testing.expect(
		t,
		clip_box.x >= dialog_box.x &&
		clip_box.x + clip_box.width <= dialog_box.x + dialog_box.width,
	)
	// Verify paint clips text so pixels outside the dialog remain background.
	paint(p, dialog_cmds, 960, 640)
	left_outside := sdl.Rect{i32(dialog_box.x) - 30, i32(clip_box.y + clip_box.height / 2), 20, 1}
	right_outside := sdl.Rect {
		i32(dialog_box.x + dialog_box.width) + 10,
		i32(clip_box.y + clip_box.height / 2),
		20,
		1,
	}
	probes := [2]sdl.Rect{left_outside, right_outside}
	for &probe in probes {
		surface := sdl.RenderReadPixels(p.renderer, &probe)
		if !testing.expect(t, surface != nil) {continue}
		defer sdl.DestroySurface(surface)
		for x in 0 ..< probe.w {
			r, green, blue, alpha: u8
			sdl_check(sdl.ReadSurfacePixel(surface, x, 0, &r, &green, &blue, &alpha))
			testing.expect(
				t,
				r <= u8(theme.background[0]) &&
				green <= u8(theme.background[1]) &&
				blue <= u8(theme.background[2]),
			)
		}
	}
}

@(test)
caret_blinks_on_deadline_and_pauses_when_selecting_or_unfocused :: proc(t: ^testing.T) {
	b: Browser
	defer browser_destroy(&b)
	b.path = strings.clone("/tmp")
	path_edit_start(&b)
	text_edit.perform_command(&b.header.edit.text, .End)
	path_edit_caret_reset(&b.header.edit, 1000)
	testing.expect(t, !b.header.edit.caret_hidden)
	testing.expect_value(t, ui_wait_timeout(&b, 1000), i32(CARET_BLINK_MS))
	testing.expect(t, !path_edit_update(&b, 1000 + CARET_BLINK_MS - 1))
	testing.expect(t, path_edit_update(&b, 1000 + CARET_BLINK_MS))
	testing.expect(t, b.header.edit.caret_hidden)
	testing.expect(t, path_edit_update(&b, 1000 + 2 * CARET_BLINK_MS))
	testing.expect(t, !b.header.edit.caret_hidden)
	// Selection suppresses the blink timer.
	text_edit.perform_command(&b.header.edit.text, .Select_All)
	testing.expect(t, !path_edit_caret_blinking(&b))
	testing.expect_value(t, ui_wait_timeout(&b, 2000), i32(-1))
	// Losing focus suppresses the blink timer; regaining focus resets it.
	text_edit.perform_command(&b.header.edit.text, .End)
	testing.expect(t, path_edit_caret_blinking(&b))
	g, running := geometry(960, 640, 1), true
	lost := sdl.Event {
		window = {type = .WINDOW_FOCUS_LOST},
	}
	testing.expect(t, handle_event(&b, &lost, g, &running))
	testing.expect(t, b.unfocused && !path_edit_caret_blinking(&b))
	testing.expect_value(t, ui_wait_timeout(&b, 2000), i32(-1))
	gained := sdl.Event {
		window = {type = .WINDOW_FOCUS_GAINED},
	}
	testing.expect(t, handle_event(&b, &gained, g, &running))
	testing.expect(t, !b.unfocused && path_edit_caret_blinking(&b) && !b.header.edit.caret_hidden)
}

@(test)
input_history_is_bounded_and_cleared_on_close :: proc(t: ^testing.T) {
	b: Browser
	defer browser_destroy(&b)
	b.path = strings.clone("/test")
	path_edit_start(&b)
	// Use a short interval to test retention without waiting between edits.
	b.header.edit.text.undo_timeout = time.Nanosecond
	for _ in 0 ..< 110 {path_edit_replace(&b, "x")}
	testing.expect_value(t, len(b.header.edit.text.undo), 100)

	// Close with both stacks populated, so the allocator checks cover their cleanup.
	g, running := geometry(960, 640, 1), true
	event := sdl.Event {
		key = {type = .KEY_DOWN, key = sdl.K_Z, mod = sdl.KMOD_CTRL},
	}
	_ = handle_event(&b, &event, g, &running)
	testing.expect_value(t, len(b.header.edit.text.redo), 1)
	path_edit_end(&b.header.edit)
	path_edit_start(&b)
	testing.expect_value(t, strings.to_string(b.header.edit.buffer), b.path)
	testing.expect_value(t, len(b.header.edit.text.undo), 0)
	testing.expect_value(t, len(b.header.edit.text.redo), 0)
}

@(test)
path_editor_word_delete_preserves_undo_selection :: proc(t: ^testing.T) {
	for item in ([?]struct {
			selection: [2]int,
			expected:  string,
		}{{{20, 20}, "/home/user/"}, {{6, 1}, "/user/Downloads"}}) {
		b: Browser
		defer browser_destroy(&b)
		b.path = strings.clone("/home/user/Downloads")
		path_edit_start(&b)
		b.header.edit.text.selection = item.selection
		g, running := geometry(960, 640, 1), true
		event := sdl.Event {
			key = {type = .KEY_DOWN, key = sdl.K_BACKSPACE, mod = sdl.KMOD_CTRL},
		}
		_ = handle_event(&b, &event, g, &running)
		testing.expect_value(t, strings.to_string(b.header.edit.buffer), item.expected)
		event.key.key = sdl.K_Z
		_ = handle_event(&b, &event, g, &running)
		testing.expect_value(t, strings.to_string(b.header.edit.buffer), b.path)
		testing.expect_value(t, b.header.edit.text.selection, item.selection)
		event.key.mod |= sdl.KMOD_SHIFT
		_ = handle_event(&b, &event, g, &running)
		testing.expect_value(t, strings.to_string(b.header.edit.buffer), item.expected)
		testing.expect(t, len(b.transfers) == 0)
	}
}

@(test)
path_editor_word_shortcuts :: proc(t: ^testing.T) {
	b: Browser
	defer browser_destroy(&b)
	b.path = strings.clone("/test")
	g, running := geometry(960, 640, 1), true
	cases := [?]struct {
		value:            string,
		cursor:           int,
		key:              sdl.Keycode,
		shift:            bool,
		expected:         string,
		position, anchor: int,
	} {
		{"/home/user/Downloads", 20, sdl.K_BACKSPACE, false, "/home/user/", 11, 11},
		{"/home/user/Downloads", 11, sdl.K_LEFT, false, "/home/user/Downloads", 6, 6},
		{"/home/user/Downloads", 11, sdl.K_DELETE, false, "/home/user/", 11, 11},
		{"alpha beta.txt", 14, sdl.K_BACKSPACE, false, "alpha beta.", 11, 11},
		{"alpha beta.txt", 14, sdl.K_LEFT, true, "alpha beta.txt", 11, 14},
		{"alpha beta.txt", 6, sdl.K_RIGHT, true, "alpha beta.txt", 10, 6},
		{"alpha beta.txt", 0, sdl.K_RIGHT, false, "alpha beta.txt", 6, 6},
		{"report-final.txt", 12, sdl.K_BACKSPACE, false, "report-.txt", 7, 7},
		{"report_final.txt", 12, sdl.K_BACKSPACE, false, ".txt", 0, 0},
		{"雪 a\u0301/👩‍💻", 19, sdl.K_BACKSPACE, false, "雪 a\u0301/", 8, 8},
		{"alpha\u00a0beta", 0, sdl.K_RIGHT, false, "alpha\u00a0beta", 7, 7},
		{"one two", 0, sdl.K_DELETE, true, "two", 0, 0},
	}
	for item in cases {
		path_edit_start(&b)
		text_edit.perform_command(&b.header.edit.text, .Select_All)
		path_edit_replace(&b, item.value)
		b.header.edit.text.selection = {item.cursor, item.cursor}
		mods := sdl.KMOD_CTRL
		if item.shift {mods |= sdl.KMOD_SHIFT}
		event := sdl.Event {
			key = {type = .KEY_DOWN, key = item.key, mod = mods},
		}
		_ = handle_event(&b, &event, g, &running)
		testing.expect_value(t, strings.to_string(b.header.edit.buffer), item.expected)
		testing.expect_value(t, b.header.edit.text.selection, [2]int{item.position, item.anchor})
		testing.expect(t, len(b.transfers) == 0)
	}
}
