package main

import clay "../vendor/clay"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

drag_target :: proc(b: ^Browser, g: Geometry, x, y: f32) -> (path: string, id: u32) {
	if b.storage == nil || b.header.edit.active || b.menu.active {return}
	if x < 0 || y < 0 || x >= g.width || y >= g.height - g.footer {return}
	if y < g.header {
		target := header_target(&b.header, x, y)
		for crumb, i in b.header.crumbs {
			if target == clay.ID("crumb", u32(i)).id {return b.header.path[:crumb.end], target}
		}
		return
	}
	if x < g.sidebar {
		index := row_at(places_geometry(g), y, b.places.first, len(b.places.entries))
		if index < 0 {return}
		place := b.places.entries[index]
		if place.section || place.path == "" {return}
		return place.path, clay.ID("place", u32(index)).id
	}
	if y < g.list_top || y >= list_bottom(g) || b.path == TRASH_PATH {return}
	index := item_at(g, x, y, b.first, len(b.visible))
	if index < 0 {return b.path, clay.ID("files-viewport").id}
	entry := b.entries[b.visible[index]]
	if entry.type == .Directory ||
	   entry.type == .Symlink {return entry.fullpath, clay.ID("row", u32(b.visible[index])).id}
	return
}

drag_destination_update :: proc(b: ^Browser, g: Geometry, x, y: f32) {
	d := b.file_drag
	path, id := drag_target(b, g, x, y)
	for source in d.paths {
		parent, _ := os.split_path(source)
		if path_contains(source, path) ||
		   strings.trim_suffix(parent, "/") ==
			   strings.trim_suffix(path, "/") {path, id = "", 0; break}
	}
	if d.target != path {delete(d.target); d.target = strings.clone(path)}
	d.target_id = id
}

file_drag_disarm :: proc(d: ^File_Drag) {
	file_paths_destroy(d.paths)
	d.paths = nil
	delete(d.clicked)
	d.clicked = ""
	d.armed, d.collapse, d.toggle = false, false, false
}

file_drag_cancel_press :: proc(b: ^Browser) {
	if b.file_drag != nil && b.file_drag.source == nil {file_drag_disarm(b.file_drag)}
}

file_drag_press :: proc(b: ^Browser, index: int, event: ^sdl.Event, mods: sdl.Keymod) {
	d := b.file_drag
	marked := b.marks[b.visible[index]]
	ctrl, shift := mods & sdl.KMOD_CTRL != {}, mods & sdl.KMOD_SHIFT != {}
	eligible :=
		d != nil &&
		d.source == nil &&
		d.pressed &&
		event.button.clicks == 1 &&
		b.path != TRASH_PATH
	defer_selection := eligible && marked && !shift && (ctrl || len(b.marks) > 1)
	if !defer_selection {selection_click(b, index, ctrl, shift)}
	if !eligible {return}
	file_drag_disarm(d)
	d.paths, d.clicked = selection_paths(b), strings.clone(b.entries[b.visible[index]].fullpath)
	d.icon_kind = len(d.paths) > 1 ? .CopyPath : entry_icon(b.entries[b.visible[index]])
	d.press_x, d.press_y = event.button.x, event.button.y
	d.armed, d.collapse, d.toggle = true, defer_selection && !ctrl, defer_selection && ctrl
}

file_drag_release :: proc(b: ^Browser) -> bool {
	d := b.file_drag
	if d == nil || !d.armed {return false}
	for source, i in b.visible {
		if b.entries[source].fullpath == d.clicked {
			if d.toggle {selection_click(b, i, true, false)} else if d.collapse {selection_single(b, i)}
			break
		}
	}
	file_drag_disarm(d)
	return true
}

file_drag_motion :: proc(b: ^Browser, g: Geometry, x, y: f32) -> bool {
	d := b.file_drag
	if d == nil || !d.armed || !d.pressed {return false}
	if max(abs(x - d.press_x), abs(y - d.press_y)) < 6 * g.scale {return false}
	if len(d.paths) == 0 {file_drag_disarm(d); return false}
	d.source = drag_source_begin(d)
	if d.source ==
	   nil {file_drag_disarm(d); browser_message(b, "cannot start a file drag"); return true}
	d.armed, d.collapse, d.toggle = false, false, false
	return true
}

file_drop_start :: proc(b: ^Browser, paths: [dynamic]string, target: string) {
	if b.storage == nil || target == "" {
		file_paths_destroy(paths)
		browser_message(b, "cannot drop files here")
		return
	}
	op := new(File_Operation)
	if target == TRASH_PATH {
		op.kind = .Trash
		op.sources, op.target = paths, strings.clone(b.path)
		op.trash_home = trash_home_path()
	} else {
		op.kind = file_drop_action(paths[:], target)
		op.sources, op.target = paths, strings.clone(target)
	}
	if !file_operation_launch(b, op) {file_operation_destroy(op)}
}
