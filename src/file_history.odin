package main

import "core:os"
import "core:strings"

File_Action :: enum {
	Copy,
	Move,
	Compress,
	Extract,
	Trash,
	Delete,
	Rename,
	New_Folder,
	Restore,
	List_Trash,
	Empty_Trash,
	Open_With,
}
File_Action_Set :: bit_set[File_Action]

// Present-tense verbs for status messages. Read/empty trash and open-with
// report their own results before the shared failure summary can run.
@(rodata)
FILE_ACTION_VERBS := [File_Action]string {
	.Copy        = "copy",
	.Move        = "move",
	.Compress    = "compress",
	.Extract     = "extract",
	.Trash       = "move to trash",
	.Delete      = "delete",
	.Rename      = "rename",
	.New_Folder  = "create folder",
	.Restore     = "restore",
	.List_Trash  = "read trash",
	.Empty_Trash = "empty trash",
	.Open_With   = "open",
}

File_History_Mode :: enum {
	Record,
	Undo,
	Redo,
}

File_Change :: struct {
	path, alternate, trash_info: string, // Owned paths. No filesystem data is freed with this record.
	device:                      u64,
	inode:                       u128,
}

File_Batch :: struct {
	kind:    File_Action,
	target:  string,
	changes: [dynamic]File_Change,
}

file_change_destroy :: proc(change: File_Change) {
	delete(change.path)
	delete(change.alternate)
	delete(change.trash_info)
}

file_changes_destroy :: proc(changes: [dynamic]File_Change) {
	for change in changes {file_change_destroy(change)}
	delete(changes)
}

file_history_clear :: proc(history: ^[dynamic]File_Batch) {
	for batch in history^ {delete(batch.target); file_changes_destroy(batch.changes)}
	delete(history^)
	history^ = nil
}

file_history_push :: proc(history: ^[dynamic]File_Batch, batch: File_Batch) {
	if len(batch.changes) == 0 {delete(batch.target); delete(batch.changes); return}
	if len(history^) == 32 {
		delete(history^[0].target)
		file_changes_destroy(history^[0].changes)
		ordered_remove(history, 0)
	}
	append(history, batch)
}

file_change_capture :: proc(path: string) -> (change: File_Change, err: os.Error) {
	info := os.lstat(path, context.allocator) or_return
	defer os.file_info_delete(info, context.allocator)
	return {path = strings.clone(path), device = info.device, inode = info.inode}, nil
}

file_change_check :: proc(change: File_Change, path: string) -> os.Error {
	info := os.lstat(path, context.allocator) or_return
	defer os.file_info_delete(info, context.allocator)
	if info.device != change.device || info.inode != change.inode {return .Invalid_File}
	return nil
}

file_history_apply :: proc(b: ^Browser, op: ^File_Operation) {
	if op.history == .Record {
		if len(op.changes) == 0 {return}
		file_history_clear(&b.redo_files)
		file_history_push(&b.undo_files, {op.kind, strings.clone(op.target), op.changes})
		op.changes = nil
		return
	}
	from, to := &b.undo_files, &b.redo_files
	if op.history == .Redo {from, to = to, from}
	// Partial success stays reversible. Failed items remain on their original stack.
	file_history_push(from, {op.kind, strings.clone(op.target), op.changes})
	file_history_push(to, {op.kind, strings.clone(op.target), op.applied})
	op.changes, op.applied = nil, nil
}

file_history_start :: proc(b: ^Browser, redo: bool) {
	if len(b.transfers) > 0 {return}
	if b.storage == nil {browser_message(b, "file operations are unavailable"); return}
	from := &b.undo_files
	if redo {from = &b.redo_files}
	if len(from^) == 0 {return}
	batch := pop(from)
	op := new(File_Operation)
	op.kind, op.target, op.changes = batch.kind, batch.target, batch.changes
	op.history = redo ? .Redo : .Undo
	op.trash_home = trash_home_path()
	if !file_operation_launch(b, op) {
		file_history_push(from, batch)
		op.target, op.changes = "", nil
		file_operation_destroy(op)
	}
}

file_history_to_trash :: proc(op: ^File_Operation) -> bool {
	return(
		op.kind in File_Action_Set{.Copy, .Compress, .Extract, .New_Folder, .Restore} &&
			op.history == .Undo ||
		op.kind == .Trash && op.history == .Redo \
	)
}

trash_records_destroy :: proc(records: map[string]File_Change) {
	for _, record in records {file_change_destroy(record)}
	delete(records)
}
