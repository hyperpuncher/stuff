package main

import "core:fmt"
import "core:os"
import "core:strings"

trash_view_apply :: proc(b: ^Browser, op: ^File_Operation) -> bool {
	if b.pending_trash != op {return false}
	b.pending_trash = nil
	if b.path != TRASH_PATH {b.trash_requested = false; return false}
	location, cursor := browser_location(b), b.selected
	defer history_entry_destroy(location)
	os.file_info_slice_delete(b.entries, context.allocator)
	trash_records_destroy(b.trash_records)
	b.entries = make([]os.File_Info, len(op.listed))
	copy(b.entries, op.listed[:])
	delete(op.listed)
	op.listed = nil
	b.trash_records, op.records = op.records, nil
	browser_filter(b)
	browser_restore_location(b, location, cursor)
	if op.error !=
	   "" {browser_message(b, fmt.tprintf("cannot read some trash locations: %s", op.error))}
	if b.trash_requested {_ = trash_view_request(b)}
	return true
}

file_restore_start :: proc(b: ^Browser) {
	if b.path != TRASH_PATH || len(b.transfers) > 0 || b.storage == nil {return}
	paths := selection_paths(b)
	if len(paths) == 0 {file_paths_destroy(paths); return}
	op := new(File_Operation)
	op.kind, op.sources, op.target = .Restore, paths, strings.clone(TRASH_PATH)
	for path in paths {
		record := b.trash_records[path]
		append(
			&op.restores,
			File_Change {
				path = strings.clone(record.path),
				alternate = strings.clone(record.alternate),
				trash_info = strings.clone(record.trash_info),
				device = record.device,
				inode = record.inode,
			},
		)
	}
	if !file_operation_launch(b, op) {file_operation_destroy(op)}
}

trash_empty_start :: proc(b: ^Browser) {
	if len(b.transfers) > 0 || b.pending_trash != nil || b.storage == nil {return}
	op := new(File_Operation)
	op.kind, op.target, op.trash_home = .Empty_Trash, strings.clone(TRASH_PATH), trash_home_path()
	if !file_operation_launch(b, op) {file_operation_destroy(op)}
}
