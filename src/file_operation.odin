package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import sdl "vendor:sdl3"

File_Operation :: struct {
	kind:                            File_Action,
	history:                         File_History_Mode,
	count:                           int, // Immutable after launch, including while history lists move.
	changes, applied:                [dynamic]File_Change,
	restores:                        [dynamic]File_Change,
	listed:                          [dynamic]os.File_Info,
	records:                         map[string]File_Change,
	sources:                         [dynamic]string,
	target, trash_home, destination: string,
	storage:                         ^Storage,
	allocator:                       mem.Allocator,
	worker:                          ^thread.Thread,
	cancel:                          bool, // Atomic. All other mutable fields belong to the worker until publication.
	failed:                          int,
	error:                           string,
	label:                           string, // Owned; immutable after launch.
	progress:                        File_Progress,
	progress_due:                    u64,
	archive_format:                  Archive_Format,
	archive_password:                string, // Owned and immutable during this attempt.
	archive_needs_password:          bool, // Worker-owned until the final result.
}

file_operation_destroy :: proc(op: ^File_Operation) {
	if op == nil {return}
	file_operation_stop(op)
	file_paths_destroy(op.sources)
	file_changes_destroy(op.changes)
	file_changes_destroy(op.applied)
	file_changes_destroy(op.restores)
	for info in op.listed {os.file_info_delete(info, context.allocator)}
	delete(op.listed)
	trash_records_destroy(op.records)
	delete(op.target)
	delete(op.destination)
	delete(op.trash_home)
	delete(op.error)
	delete(op.label)
	archive_secret_destroy(op.archive_password)
	free(op)
}

file_operation_start :: proc(b: ^Browser, trash: bool) {
	if b.path == TRASH_PATH || trash && len(b.transfers) > 0 {return}
	if b.storage == nil {browser_message(b, "file operations are unavailable"); return}
	paths: [dynamic]string
	cut := false
	if trash {paths = selection_paths(b)} else {paths, cut = file_clipboard_read(b)}
	if len(paths) == 0 {file_paths_destroy(paths); return}
	op := new(File_Operation)
	op.kind = trash ? .Trash : (cut ? .Move : .Copy)
	op.sources = paths
	op.target = strings.clone(b.path)
	if trash {op.trash_home = trash_home_path()}
	if !file_operation_launch(b, op) {
		file_operation_destroy(op)
	} else if !trash && cut {
		_ = sdl.ClearClipboardData()
		browser_cut_clear(b)
	}
}

file_operation_parallel :: proc(op: ^File_Operation) -> bool {
	return op.history == .Record && op.kind in File_Action_Set{.Copy, .Compress, .Extract}
}

file_operation_launch :: proc(b: ^Browser, op: ^File_Operation) -> bool {
	for job in b.transfers {
		if !file_operation_parallel(op) || !file_operation_parallel(job.op) {
			browser_message(b, "another file operation is running")
			return false
		}
	}
	op.storage, op.allocator = b.storage, context.allocator
	op.count = len(op.sources) + len(op.changes)
	path := op.destination
	if len(op.sources) > 0 && op.kind != .New_Folder {path = op.sources[0]}
	if len(op.changes) > 0 {path = op.changes[0].path}
	_, name := os.split_path(path)
	if name == "" {name = path}
	if op.kind == .Compress && op.history == .Record {
		op.label = strings.clone(os.base(op.destination))
	} else if op.count == 1 {op.label = strings.clone(name)} else if op.count > 1 {
		op.label = fmt.aprintf("%d %s", op.count, op.kind == .Copy ? "files" : "items")
	} else {op.label = strings.clone("trash")}
	op.progress.total = u64(op.count)
	if (op.kind == .Copy || op.kind == .Compress) &&
	   op.history == .Record {op.progress.phase = .Preparing}
	if op.kind == .Open_With {op.progress.total = 0}
	initial := op.progress
	if !file_operation_spawn(op) {browser_message(b, "cannot start file operation"); return false}
	append(&b.transfers, File_Transfer{op = op, progress = initial})
	browser_message(b, "")
	return true
}

file_operation_failed :: proc(op: ^File_Operation, path: string, err: os.Error) {
	op.failed += 1
	if op.error != "" {return}
	_, name := os.split_path(path)
	op.error = fmt.aprintf("%s: %s", name, os.error_string(err))
}

file_operation_apply :: proc(b: ^Browser, op: ^File_Operation) -> bool {
	if op.kind == .List_Trash {return trash_view_apply(b, op)}
	index := -1
	for job, i in b.transfers {if job.op == op {index = i; break}}
	if index < 0 {return false}
	ordered_remove(&b.transfers, index)
	if index < b.transfer_first {b.transfer_first -= 1}
	cancelled := sync.atomic_load(&op.cancel)
	if op.kind == .Open_With {
		if cancelled {browser_message(b, "operation cancelled")} else if op.error != "" {browser_message(b, op.error)}
		return true
	}
	if op.kind == .Extract && op.archive_needs_password && !cancelled {
		append(
			&b.archive_requests,
			Archive_Request{strings.clone(op.sources[0]), strings.clone(op.target)},
		)
		browser_message(
			b,
			op.archive_password == "" ? "this archive needs a password" : "incorrect password",
		)
		return true
	}
	if op.kind == .Empty_Trash {
		if len(op.applied) > 0 {
			generation := b.size_generation
			size_cancel(b)
			// Keep unrelated completed totals from being queued again.
			for _, &cached in b.sizes {
				if cached.state != .Pending &&
				   cached.request == generation {cached.request = b.size_generation}
			}
		}
	} else {
		size_cancel(b)
		size_cache_invalidate(b, op.target, descendants = false)
		size_cache_invalidate(b, op.destination)
	}
	focus_target := ""
	if op.kind == .Rename && len(b.visible) > 0 {
		changes := op.history == .Record ? op.changes : op.applied
		for change in changes {
			from, to := change.path, change.alternate
			if op.history == .Undo {from, to = to, from}
			if b.entries[b.visible[b.selected]].fullpath == from {focus_target = to; break}
		}
	} else if op.kind == .Extract &&
	   op.history == .Record &&
	   op.failed == 0 &&
	   len(op.changes) > 0 {
		focus_target = op.changes[0].path
	}
	refresh := b.path == op.target
	for changes in ([?][dynamic]File_Change{op.changes, op.applied}) {
		for change in changes {
			size_cache_invalidate(b, change.path)
			size_cache_invalidate(b, change.alternate)
			parent, _ := os.split_path(change.path)
			if strings.trim_suffix(parent, "/") ==
			   strings.trim_suffix(b.path, "/") {refresh = true}
			if change.alternate != "" {
				alt_parent, _ := os.split_path(change.alternate)
				if strings.trim_suffix(alt_parent, "/") ==
				   strings.trim_suffix(b.path, "/") {refresh = true}
			}
		}
	}
	if op.kind != .Delete {file_history_apply(b, op)}
	// Reject snapshots read before this operation completed.
	if refresh || b.path == TRASH_PATH {watch_refresh(b.watch)}
	// Refresh only the affected folder. Completion must not change navigation.
	if b.path == TRASH_PATH {_ = trash_view_request(b)} else if refresh {
		location := browser_location(b)
		selected_target := focus_target
		if op.failed == 0 && b.header.edit.waiting == op {selected_target = op.destination}
		if selected_target != "" {
			delete(location.selected_name)
			_, name := os.split_path(selected_target)
			location.selected_name = strings.clone(name)
		}
		defer history_entry_destroy(location)
		cursor := b.selected
		if err := browser_load(b, b.path); err != nil {
			browser_message(b, fmt.tprintf("cannot refresh folder: %v", err))
		} else {
			browser_restore_location(b, location, cursor)
			if selected_target != "" {b.reveal = true}
		}
	}
	if cancelled {browser_message(b, "operation cancelled")}
	if op.kind == .Empty_Trash {
		if op.failed > 0 {browser_message(b, fmt.tprintf("cannot empty trash: %s", op.error))}
		return true
	}
	if op.failed > 0 {
		verb := FILE_ACTION_VERBS[op.kind]
		if op.history != .Record {verb = op.history == .Undo ? "undo" : "redo"}
		browser_message(
			b,
			fmt.tprintf(
				"cannot %s %d of %d items: %s",
				verb,
				op.failed,
				op.history == .Record ? len(op.sources) : op.count,
				op.error,
			),
		)
	}
	if b.header.edit.waiting == op {
		b.header.edit.waiting = nil
		if op.failed == 0 {path_edit_end(&b.header.edit)}
	}
	storage_refresh(b.storage)
	return true
}

open_with_start :: proc(b: ^Browser) {
	if len(b.marks) != 1 || len(b.transfers) > 0 || b.storage == nil {return}
	op := new(File_Operation)
	op.kind, op.sources = .Open_With, selection_paths(b)
	op.target = strings.clone(b.path)
	if !file_operation_launch(b, op) {file_operation_destroy(op)}
}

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
