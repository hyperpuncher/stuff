package main

import "core:os"

// Takes ownership of the latest listing. Preserve marks and focus by path/name,
// as on tab activation, without changing navigation, search, or scroll offsets.
browser_replace_entries :: proc(b: ^Browser, entries: []os.File_Info) {
	location, cursor := browser_location(b), b.selected
	selected_type: os.File_Type
	if len(b.visible) > 0 {selected_type = b.entries[b.visible[b.selected]].type}
	defer history_entry_destroy(location)
	marked := make(map[string]os.File_Type)
	defer delete(marked)
	for source in b.marks {entry := b.entries[source]; marked[entry.fullpath] = entry.type}
	anchor := ""
	if b.anchor >= 0 &&
	   b.anchor < len(b.visible) {anchor = b.entries[b.visible[b.anchor]].fullpath}
	old := b.entries
	defer os.file_info_slice_delete(old, context.allocator)
	b.entries = entries
	if !b.autoscroll.places {b.autoscroll.target = 0}
	file_drag_cancel_press(b)
	sort_restore(b)
	browser_sort_entries(b)
	browser_filter(b)
	browser_restore_location(b, location, cursor)
	selection_clear(b)
	changed_types := false
	for source, row in b.visible {
		entry := b.entries[source]
		if previous, exists := marked[entry.fullpath]; exists {
			selection_mark(b, row, true)
			changed_types = changed_types || previous != entry.type
		}
		if entry.fullpath == anchor {b.anchor = row}
	}
	if b.menu.active &&
	   !b.menu.places &&
	   (changed_types ||
			   len(b.marks) != len(marked) ||
			   len(b.visible) == 0 ||
			   b.entries[b.visible[b.selected]].type != selected_type) {b.menu = {}}
}
