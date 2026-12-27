package main

import clay "../vendor/clay"
import "base:runtime"
import "core:fmt"
import "core:os"
import sdl "vendor:sdl3"

handle_event :: proc(b: ^Browser, event: ^sdl.Event, g: Geometry, running: ^bool) -> bool {
	autoscroll_stopped := false
	if b.autoscroll.active || b.autoscroll.target > 0 {
		#partial switch event.type {
		case .MOUSE_MOTION:
			autoscroll_motion(b, g, event.motion.x, event.motion.y)
			return false
		case .MOUSE_BUTTON_UP:
			if event.button.button == sdl.BUTTON_MIDDLE {
				click := b.autoscroll
				b.autoscroll = {}
				if click.target > 0 && sdl.GetTicks() - click.pressed < 250 {
					err: os.Error
					if click.places {
						err = place_open(b, click.target - 1, new_tab = true)
					} else if click.target <= len(b.entries) {
						err = tab_open(b, b.entries[click.target - 1].fullpath, activate = false)
					}
					if err != nil {
						browser_message(b, fmt.tprintf("cannot read folder: %v", err))
					}
				}
				return true
			}
			return false
		case .KEY_DOWN,
		     .MOUSE_BUTTON_DOWN,
		     .MOUSE_WHEEL,
		     .WINDOW_MOUSE_LEAVE,
		     .WINDOW_FOCUS_LOST,
		     .WINDOW_HIDDEN,
		     .WINDOW_MINIMIZED,
		     .WINDOW_PIXEL_SIZE_CHANGED,
		     .WINDOW_DISPLAY_SCALE_CHANGED,
		     .DROP_BEGIN:
			b.autoscroll = {}
			autoscroll_stopped = true
			// A stop click must not select or open the row underneath it.
			if event.type == .MOUSE_BUTTON_DOWN ||
			   event.type == .KEY_DOWN && event.key.key == sdl.K_ESCAPE {return true}
		}
	}
	selection_cancelled := b.selection_drag.active
	if selection_drag_input(b, event, g) {return true}
	selection_cancelled = selection_cancelled && !b.selection_drag.active
	if file_drop_input(b, event, g) {return true}
	pointer_changed := false
	#partial switch event.type {
	case .MOUSE_MOTION:
		if file_drag_motion(b, g, event.motion.x, event.motion.y) {return true}
		menu_changed := b.menu.active && b.menu.selected >= 0
		if b.menu.active {b.menu.selected = -1}
		changed := pointer_move(b, g, event.motion.x, event.motion.y)
		if b.header.edit.dragging {path_edit_click(&b.header.edit, g, event.motion.x, true); return true}
		return scrollbar_motion(b, g, event.motion.x, event.motion.y) || changed || menu_changed
	case .WINDOW_FOCUS_GAINED:
		was := b.unfocused
		b.unfocused = false
		if b.header.edit.active {path_edit_caret_reset(&b.header.edit)}
		return was && b.header.edit.active
	case .WINDOW_MOUSE_LEAVE, .WINDOW_FOCUS_LOST:
		focus_lost := event.type == .WINDOW_FOCUS_LOST
		if focus_lost {file_drag_cancel_press(b); b.unfocused = true}
		cancelled := focus_lost && (b.drag.active || b.menu.active || b.header.edit.active)
		if focus_lost {b.drag = {}; b.menu.active = false; b.header.edit.dragging = false; b.pressed = 0}
		b.pointer.active = false
		return hover_update(b, g) || cancelled || autoscroll_stopped || selection_cancelled
	case .KEY_DOWN:
		file_drag_cancel_press(b)
		pointer_changed = b.drag.active || b.pressed != 0
		b.drag = {}
		b.pressed = 0
		b.pointer.active = false
		pointer_changed = hover_update(b, g) || pointer_changed
	case .MOUSE_BUTTON_DOWN:
		pointer_changed = pointer_move(b, g, event.button.x, event.button.y)
	case .MOUSE_WHEEL:
		pointer_changed = pointer_move(b, g, event.wheel.mouse_x, event.wheel.mouse_y)
	}
	changed, err := handle_input(b, event, g, running)
	if err != nil {browser_message(b, fmt.tprintf("cannot read folder: %v", err))}
	return changed || pointer_changed || autoscroll_stopped || selection_cancelled
}

selection_key :: proc(
	key: sdl.Keycode,
	selected: ^int,
	count, rows: int,
	stride: int = 1,
	grid := false,
) -> bool {
	switch key {
	case sdl.K_UP, sdl.K_K:
		selected^ -= max(1, stride)
	case sdl.K_DOWN, sdl.K_J:
		selected^ += max(1, stride)
	case sdl.K_LEFT, sdl.K_RIGHT, sdl.K_H, sdl.K_L:
		if !grid {return false}
		selected^ += key == sdl.K_LEFT || key == sdl.K_H ? -1 : 1
	case sdl.K_HOME:
		selected^ = 0
	case sdl.K_END:
		selected^ = count - 1
	case sdl.K_PAGEUP:
		selected^ -= rows
	case sdl.K_PAGEDOWN:
		selected^ += rows
	case:
		return false
	}
	return true
}

handle_input :: proc(
	b: ^Browser,
	event: ^sdl.Event,
	g: Geometry,
	running: ^bool,
) -> (
	changed: bool,
	err: os.Error,
) {
	if file_progress_input(b, event, g) {return true, nil}
	if handled, tab_err := tabs_input(b, event, g, running); handled {return true, tab_err}
	if handled, edit_err := path_edit_input(b, event, g); handled {return true, edit_err}
	if menu_input(b, event, g) {return true, nil}
	#partial switch event.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		running^ = false
		return false, nil
	case .WINDOW_HIDDEN, .WINDOW_MINIMIZED:
		storage_visible(b.storage, false)
		return false, nil
	case .WINDOW_SHOWN, .WINDOW_RESTORED:
		storage_visible(b.storage, true)
		return true, nil
	case .CLIPBOARD_UPDATE:
		if len(b.cut_paths) > 0 &&
		   !file_clipboard_has_cut() {browser_cut_clear(b); return true, nil}
		return false, nil
	case .WINDOW_EXPOSED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED:
		return true, nil
	case .KEY_DOWN:
		if event.key.mod & (sdl.KMOD_ALT | sdl.KMOD_GUI) != {} {return false, nil}
		ctrl := event.key.mod & sdl.KMOD_CTRL != {}
		if ctrl && (event.key.key == sdl.K_1 || event.key.key == sdl.K_2) {
			return !event.key.repeat && view_set_icons(b, event.key.key == sdl.K_2), nil
		}
		shift := event.key.mod & sdl.KMOD_SHIFT != {}
		if ctrl && event.key.key == sdl.K_Z {
			if event.key.repeat {return false, nil}
			file_history_start(b, shift)
			return true, nil
		}
		if ctrl && event.key.key == sdl.K_H {
			if event.key.repeat {return false, nil}
			b.show_hidden = !b.show_hidden
			browser_filter(b)
			view_reveal(b, g)
			return true, nil
		}
		if !b.places.focused {
			key := event.key.key
			cut := ctrl && key == sdl.K_X
			copy := ctrl && (key == sdl.K_C || key == sdl.K_INSERT && !shift)
			paste := ctrl && key == sdl.K_V || shift && !ctrl && key == sdl.K_INSERT
			all := ctrl && key == sdl.K_A
			trash := key == sdl.K_DELETE && !shift && !ctrl
			perm_delete := key == sdl.K_DELETE && shift && !ctrl
			toggle := key == sdl.K_SPACE
			if cut || copy || paste || all || trash || perm_delete || toggle {
				if event.key.repeat {return false, nil}
				if cut {file_clipboard_copy(b, cut = true)}
				if copy {file_clipboard_copy(b)}
				if paste {file_operation_start(b, false)}
				if all {selection_all(b)}
				if trash {file_operation_start(b, true)}
				if perm_delete {file_delete_dialog_start(b)}
				if toggle {selection_toggle(b, b.selected)}
				return true, nil
			}
			if key == sdl.K_ESCAPE {selection_clear(b); return true, nil}
		}
		grid := !b.places.focused && g.grid
		if event.key.repeat &&
		   (event.key.key == sdl.K_TAB ||
				   event.key.key == sdl.K_RETURN ||
				   event.key.key == sdl.K_L && !grid) {return false, nil}
		if event.key.key == sdl.K_TAB {
			b.places.focused = !b.places.focused
			if b.places.focused {
				active := places_active(&b.places, b.path)
				if active >= 0 {b.places.selected = active}
				places_reveal(&b.places, places_geometry(g).rows)
			}
			return true, nil
		}
		if b.places.focused && event.key.key == sdl.K_E && event.key.mod & sdl.KMOD_CTRL != {} {
			return true, place_open(b, b.places.selected, true)
		}
		selected, count, rows := &b.selected, len(b.visible), g.rows
		if b.places.focused {
			selected, count = &b.places.selected, len(b.places.entries)
			rows = places_geometry(g).rows
		}
		if selection_key(
			event.key.key,
			selected,
			count,
			rows,
			b.places.focused ? 1 : g.stride,
			grid,
		) {
			if b.places.focused {places_reveal(&b.places, rows)} else {view_reveal(b, g)}
			if !b.places.focused {
				if shift {selection_extend(b, b.selected, ctrl)} else if ctrl {b.anchor = b.selected} else {selection_single(b, b.selected)}
			}
			if b.places.focused && count > 0 && b.places.entries[selected^].section {
				backward :=
					event.key.key == sdl.K_UP ||
					event.key.key == sdl.K_K ||
					event.key.key == sdl.K_PAGEUP
				direction := backward ? -1 : 1
				next := selected^ + direction
				if next < 0 || next >= count {next = selected^ - direction}
				selected^ = next
				places_reveal(&b.places, rows)
			}
			return true, nil
		}
		switch event.key.key {
		case sdl.K_RETURN, sdl.K_L:
			if b.places.focused {
				if len(b.places.entries) == 0 {return true, nil}
				b.places.focused = false
				return true, place_open(b, b.places.selected)
			}
			if !archive_extract_selection(b) {err = browser_enter(b)}
		case sdl.K_BACKSPACE, sdl.K_H:
			err = browser_parent(b)
		case:
			return false, nil
		}
		view_reveal(b, g)
		return true, err
	case .MOUSE_BUTTON_UP:
		if event.button.button == sdl.BUTTON_LEFT && b.pressed != 0 {
			was := b.pressed
			b.pressed = 0
			x, y := event.button.x, event.button.y
			if y >= 0 && y < g.header {
				target :=
					view_button_hit(b, x, y) ? clay.ID("view-mode").id : header_target(&b.header, x, y)
				if target == was {return header_click(b, x, y)}
			}
			return true, nil
		}
		if event.button.button == sdl.BUTTON_LEFT && file_drag_release(b) {return true, nil}
		if event.button.button == sdl.BUTTON_LEFT && b.drag.active {b.drag = {}; return true, nil}
		return false, nil
	case .MOUSE_WHEEL:
		changed = b.drag.active
		b.drag = {}
		dx, dy := event.wheel.x, event.wheel.y
		if event.wheel.direction == .FLIPPED {dx, dy = -dx, -dy}
		x, y := event.wheel.mouse_x, event.wheel.mouse_y
		if x < 0 || x >= g.width || y < g.header || y >= g.height - g.footer {return changed, nil}
		if x < g.sidebar {
			b.places.first = clamp(
				b.places.first - int(dy * 3),
				0,
				max(0, len(b.places.entries) - places_geometry(g).rows),
			)
			return true, nil
		}
		if sdl.GetModState() & sdl.KMOD_SHIFT != {} {
			if dx == 0 {dx = -dy}
			dy = 0
		}
		if dx != 0 {changed = table_scroll_by(b, g, dx * 3 * g.row) || changed}
		if dy != 0 {
			amount: f32 = g.grid ? 1 : 3
			b.first = view_first(g, b.first - int(dy * amount) * g.stride, len(b.visible))
			changed = true
		}
		return changed, nil
	case .MOUSE_BUTTON_DOWN:
		x, y := event.button.x, event.button.y
		switch event.button.button {
		case sdl.BUTTON_X1:
			return true, browser_history(b, true)
		case sdl.BUTTON_X2:
			return true, browser_history(b, false)
		case sdl.BUTTON_MIDDLE:
			if x >= 0 && x < g.width && y >= 0 && y < g.header {
				return header_click(b, x, y, new_tab = true)
			}
			return autoscroll_begin(b, g, x, y), nil
		case sdl.BUTTON_RIGHT:
			return menu_open_places(b, g, x, y) || menu_open(b, g, x, y), nil
		case sdl.BUTTON_LEFT:
		case:
			return false, nil
		}
		if x < 0 || x >= g.width {return false, nil}
		if y >= 0 && y < g.header {
			target :=
				view_button_hit(b, x, y) ? clay.ID("view-mode").id : header_target(&b.header, x, y)
			if target != 0 {b.pressed = target; return true, nil}
			return false, nil
		}
		if table_scrollbar_hit(b, g, x, y) {
			table_scrollbar_press(b, g, x, y)
			return true, nil
		}
		if places, hit := scrollbar_hit(b, g, x, y); hit {
			scrollbar_press(b, g, places, y)
			return true, nil
		}
		if x < g.sidebar {
			index := row_at(places_geometry(g), y, b.places.first, len(b.places.entries))
			if index < 0 || b.places.entries[index].section {return false, nil}
			unmount := place_unmount_at(b.places.entries[index], g, x)
			// opening a place hands the keyboard to its files; unmounting stays in the sidebar.
			b.places.focused = unmount
			b.places.selected = index
			return true, place_open(b, index, unmount)
		}
		if !g.grid && y >= g.header && y < g.header + g.row {
			if column, ok := column_at(g, x, table_scroll_offset(b, g)); ok {
				b.places.focused = false
				browser_set_sort(b, column)
				return true, nil
			}
			return false, nil
		}
		index := item_at(g, x, y, b.first, len(b.visible))
		if index < 0 {return selection_drag_begin(b, g, x, y), nil}
		b.places.focused = false
		mods := sdl.GetModState()
		file_drag_press(b, index, event, mods)
		if event.button.clicks == 2 &&
		   mods & (sdl.KMOD_CTRL | sdl.KMOD_SHIFT) == {} {err = browser_enter(b)}
		return true, err
	case:
		return false, nil
	}
}

ui_wait_timeout :: proc(b: ^Browser, now: u64) -> i32 {
	timeout := i32(-1)
	if len(b.opens) > 0 {timeout = 100}
	if preview_pending(b.previews) {timeout = 0}
	if b.autoscroll.active && (b.autoscroll.rate_x != 0 || b.autoscroll.rate_y != 0) {timeout = 16}
	caret_due := path_edit_caret_blinking(b) ? b.header.edit.blink_until : 0
	for deadline in ([3]u64{b.header.copied_until, b.status_until, caret_due}) {
		if deadline == 0 {continue}
		remaining := deadline > now ? i32(deadline - now) : 0
		timeout = timeout < 0 ? remaining : min(timeout, remaining)
	}
	return timeout
}

clay_error :: proc "c" (data: clay.ErrorData) {
	context = runtime.default_context()
	message := string(data.errorText.chars[:data.errorText.length])
	panic(message)
}
