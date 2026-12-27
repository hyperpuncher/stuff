#+build linux
package main

import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"
import "core:sync"
import linux "core:sys/linux"
import "core:thread"

file_operation_spawn :: proc(op: ^File_Operation) -> bool {
	op.worker = thread.create_and_start_with_data(op, file_operation_worker, name = "stuff-files")
	return op.worker != nil
}

file_operation_stop :: proc(op: ^File_Operation) {
	if op == nil || op.worker == nil {return}
	sync.atomic_store(&op.cancel, true)
	thread.destroy(op.worker)
	op.worker = nil
}

file_operation_run :: proc(op: ^File_Operation) {
	if sync.atomic_load(&op.cancel) {return}
	if op.kind == .List_Trash {trash_view_read(op); return}
	if op.kind == .Empty_Trash {trash_empty_run(op); return}
	if op.kind ==
	   .Open_With {op.error = open_with_run(op); if op.error != "" {op.failed = 1}; return}
	if op.history != .Record {file_history_run(op); return}
	if op.kind == .Compress || op.kind == .Extract {archive_run(op); return}
	if op.kind == .Move {
		dir, err := operation_target_open(op)
		if err != nil {
			op.failed = len(op.sources)
			op.error = fmt.aprintf("%s: %s", op.target, os.error_string(err))
			return
		}
		os.close(dir)
	}
	if op.kind == .Copy {
		dir, err := operation_target_open(op)
		if err != nil {
			op.failed = len(op.sources)
			op.error = fmt.aprintf("%s: %s", op.target, os.error_string(err))
			return
		}
		defer os.close(dir)
		// Count the same tree that will be copied, without following links or
		// creating destinations. The copy pass reports errors if a source changes.
		op.progress = {
			phase = .Preparing,
		}
		for source in op.sources {
			if sync.atomic_load(&op.cancel) {return}
			_ = file_copy(op, source, nil)
			op.progress.total += 1 // Publishing this top-level item.
			free_all(context.temp_allocator)
		}
		if sync.atomic_load(&op.cancel) {return}
		op.progress.phase = .Working
		file_progress_publish(op, force = true)
	}
	buffer: []u8
	if op.kind == .Copy {buffer = make([]u8, 1024 * 1024)}
	defer delete(buffer)
	mounts: [dynamic]Mount
	if op.kind == .Trash {mounts, _ = mounts_read()}
	defer mounts_destroy(mounts)
	for source, index in op.sources {
		if sync.atomic_load(&op.cancel) {break}
		defer file_progress_advance(op)
		err: os.Error
		if op.kind == .Restore {
			record := op.restores[index]
			err = file_change_check(record, source)
			if err == nil {err = trash_restore(record)}
			if err ==
			   nil {append(&op.changes, File_Change{path = strings.clone(record.path), device = record.device, inode = record.inode})}
			if err != nil {file_operation_failed(op, record.path, err)}
			continue
		}
		if op.kind == .Copy {
			err = file_copy(op, source, buffer)
		} else if op.kind == .Move {
			err = file_move(op, source, &buffer)
		} else if op.kind == .Delete {
			err = file_delete(op, source, index)
		} else if op.kind == .Rename || op.kind == .New_Folder {
			if op.kind ==
			   .Rename {err = file_rename_new(source, op.destination)} else {err = os.make_directory(op.destination)}
			if err == nil {
				change: File_Change
				change, err = file_change_capture(op.destination)
				if err == nil {
					if op.kind ==
					   .Rename {delete(change.path); change.path = strings.clone(source); change.alternate = strings.clone(op.destination)}
					append(&op.changes, change)
				}
			}
		} else {
			change: File_Change
			err = trash_file(source, op.trash_home, mounts[:], &change)
			if err == nil {append(&op.changes, change)}
		}
		if err != nil && !sync.atomic_load(&op.cancel) {file_operation_failed(op, source, err)}
		free_all(context.temp_allocator)
	}
}

file_operation_worker :: proc(data: rawptr) {
	op := cast(^File_Operation)data
	context.allocator = op.allocator
	file_operation_run(op)
	storage_publish(op.storage, {kind = .Files, files = op})
}

// Open the operation target and store its canonical path. O_DIRECTORY rejects
// pipes and devices without opening them for data.
operation_target_open :: proc(op: ^File_Operation) -> (dir: ^os.File, err: os.Error) {
	dir = directory_open(op.target) or_return
	target := strings.clone(os.name(dir))
	delete(op.target)
	op.target = target
	return
}

directory_open :: proc(
	path: string,
	flags: linux.Open_Flags = {},
) -> (
	file: ^os.File,
	err: os.Error,
) {
	path_c := strings.clone_to_cstring(path, context.temp_allocator)
	fd, open_err := linux.open(path_c, flags | {.DIRECTORY, .NONBLOCK, .CLOEXEC})
	if open_err != .NONE {return nil, open_err}
	return os.new_file(uintptr(fd), path), nil
}

file_drop_action :: proc(paths: []string, target: string) -> File_Action {
	if len(paths) == 0 {return .Copy}
	dst_info, dst_err := os.stat(target, context.temp_allocator)
	if dst_err != nil {return .Copy}
	defer os.file_info_delete(dst_info, context.temp_allocator)
	for source in paths {
		src_info, src_err := os.lstat(source, context.temp_allocator)
		if src_err != nil {return .Copy}
		same := src_info.device == dst_info.device
		os.file_info_delete(src_info, context.temp_allocator)
		if !same {return .Copy}
	}
	return .Move
}

file_rename_new :: proc(source, target: string) -> os.Error {
	a := strings.clone_to_cstring(source, context.temp_allocator)
	z := strings.clone_to_cstring(target, context.temp_allocator)
	return linux.renameat2(linux.AT_FDCWD, a, linux.AT_FDCWD, z, {.NOREPLACE})
}

file_move_path :: proc(
	op: ^File_Operation,
	source, target: string,
	buffer: ^[]u8,
) -> (
	change: File_Change,
	err: os.Error,
) {
	err = file_rename_new(source, target)
	if err == linux.Errno.EXDEV {
		info := os.lstat(source, context.allocator) or_return
		defer os.file_info_delete(info, context.allocator)
		if len(buffer^) == 0 {buffer^ = make([]u8, 1024 * 1024)}
		parent, _ := os.split_path(target)
		parent = strings.trim_suffix(parent, "/")
		if parent == "" {parent = "/"}
		stage := os.make_directory_temp(parent, ".stuff-move-", context.allocator) or_return
		defer delete(stage)
		defer os.remove_all(stage)
		payload := fmt.tprintf("%s/item", stage)
		file_copy_node(op, source, payload, buffer^) or_return
		file_rename_new(payload, target) or_return
		if info.type == .Directory {err = os.remove_all(source)} else {err = os.remove(source)}
	}
	if err != nil {return}
	change, err = file_change_capture(target)
	if err == nil {
		delete(change.path)
		change.path = strings.clone(source)
		change.alternate = strings.clone(target)
	}
	return
}

file_delete :: proc(op: ^File_Operation, source: string, index: int) -> os.Error {
	info := os.lstat(source, context.allocator) or_return
	defer os.file_info_delete(info, context.allocator)
	err := info.type == .Directory ? os.remove_all(source) : os.remove(source)
	if err == nil {
		if index < len(op.restores) && op.restores[index].trash_info != "" {
			_ = os.remove(op.restores[index].trash_info)
		}
		append(&op.applied, File_Change{path = strings.clone(source)})
	}
	return err
}

file_move :: proc(op: ^File_Operation, source: string, buffer: ^[]u8) -> os.Error {
	info := os.lstat(source, context.allocator) or_return
	defer os.file_info_delete(info, context.allocator)
	if info.type == .Directory {
		absolute := os.get_absolute_path(source, context.allocator) or_return
		defer delete(absolute)
		if path_contains(absolute, op.target) {return .Invalid_Path}
	}
	parent, name := os.split_path(source)
	if name == "" || name == "." || name == ".." {return .Invalid_Path}
	if strings.trim_suffix(parent, "/") == strings.trim_suffix(op.target, "/") {return nil}
	target := op.target == "/" ? fmt.tprintf("/%s", name) : fmt.tprintf("%s/%s", op.target, name)
	change, err := file_move_path(op, source, target, buffer)
	if err == nil {append(&op.changes, change)}
	return err
}

file_copy :: proc(op: ^File_Operation, source: string, buffer: []u8) -> os.Error {
	info := os.lstat(source, context.allocator) or_return
	defer os.file_info_delete(info, context.allocator)
	if info.type == .Directory {
		absolute := os.get_absolute_path(source, context.allocator) or_return
		defer delete(absolute)
		if path_contains(absolute, op.target) {return .Invalid_Path}
	}
	if op.progress.phase == .Preparing {return file_copy_node(op, source, "", nil)}
	// Build privately, then publish with a no-replace rename. Failed copies never
	// merge into existing folders or leave a partial file under its final name.
	stage := os.make_directory_temp(op.target, ".stuff-copy-", context.allocator) or_return
	defer delete(stage)
	defer os.remove_all(stage)
	payload := fmt.tprintf("%s/item", stage)
	file_copy_node(op, source, payload, buffer) or_return
	_, name := os.split_path(source)
	if name == "" || name == "." || name == ".." {return .Invalid_Path}
	stem, ext := name, ""
	if info.type == .Regular {
		if dot := strings.last_index_byte(name, '.'); dot > 0 {stem, ext = name[:dot], name[dot:]}
	}
	for i := 0;; i += 1 {
		if sync.atomic_load(&op.cancel) {return linux.Errno.ECANCELED}
		base := name
		if i == 1 {base = fmt.tprintf("%s (copy)%s", stem, ext)}
		if i > 1 {base = fmt.tprintf("%s (copy %d)%s", stem, i, ext)}
		target := fmt.aprintf("%s/%s", op.target, base)
		err := file_rename_new(payload, target)
		if err == nil {
			change, stat_err := file_change_capture(target)
			if stat_err == nil {append(&op.changes, change)}
			err = stat_err
		}
		delete(target)
		if err == linux.Errno.EEXIST {continue}
		return err
	}
}

file_copy_node :: proc(
	op: ^File_Operation,
	source, target: string,
	buffer: []u8,
) -> (
	err: os.Error,
) {
	if sync.atomic_load(&op.cancel) {return linux.Errno.ECANCELED}
	info := os.lstat(source, context.allocator) or_return
	defer os.file_info_delete(info, context.allocator)
	preparing := op.progress.phase == .Preparing
	// One unit per node also gives empty files, folders, and links progress.
	if preparing {op.progress.total += 1} else {op.progress.done += 1}
	defer file_progress_publish(op)
	#partial switch info.type {
	case .Symlink:
		if preparing {return nil}
		link := os.read_link(source, context.allocator) or_return
		defer delete(link)
		return os.symlink(link, target)
	case .Directory:
		if !preparing {os.make_directory(target, os.perm(0o700)) or_return}
		dir := directory_open(source, {.NOFOLLOW}) or_return
		defer os.close(dir)
		it := os.read_directory_iterator_create(dir)
		defer os.read_directory_iterator_destroy(&it)
		for child in os.read_directory_iterator(&it) {
			_, err = os.read_directory_iterator_error(&it)
			if err != nil {return}
			destination := ""
			if !preparing {destination = fmt.aprintf("%s/%s", target, child.name)}
			err = file_copy_node(op, child.fullpath, destination, buffer)
			delete(destination)
			if err != nil {return}
		}
		_, err = os.read_directory_iterator_error(&it)
		if err != nil {return}
		if preparing {return nil}
		// Keep new folders writable by their owner, including copies from read-only media.
		return os.chmod(target, info.mode | os.perm(0o700))
	case .Regular:
		if preparing {op.progress.total += u64(max(0, info.size)); return nil}
		path_c := strings.clone_to_cstring(source, context.temp_allocator)
		fd, open_err := linux.open(path_c, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
		if open_err != .NONE {return open_err}
		src := os.new_file(uintptr(fd), source)
		defer os.close(src)
		actual := os.fstat(src, context.allocator) or_return
		defer os.file_info_delete(actual, context.allocator)
		if actual.type != .Regular {return .Invalid_File}
		dst := os.open(target, {.Write, .Create, .Excl}, actual.mode) or_return
		defer os.close(dst)
		for {
			if sync.atomic_load(&op.cancel) {return linux.Errno.ECANCELED}
			n, read_err := os.read(src, buffer)
			if read_err == linux.Errno.EINTR {continue}
			if read_err != nil && read_err != io.Error.EOF {return read_err}
			if n > 0 {
				written: int
				written, err = os.write(dst, buffer[:n])
				op.progress.done += u64(written)
				file_progress_publish(op)
				if err != nil {return}
			}
			if read_err == io.Error.EOF || n == 0 {break}
		}
		return os.flush(dst)
	case:
		return .Unsupported
	}
}

file_history_run :: proc(op: ^File_Operation) {
	to_trash := file_history_to_trash(op)
	mounts: [dynamic]Mount
	if to_trash {
		mount_error: os.Error
		mounts, mount_error = mounts_read()
		if mount_error !=
		   nil {op.failed = len(op.changes); op.error = strings.clone(os.error_string(mount_error)); return}
	}
	defer mounts_destroy(mounts)
	buffer: []u8
	defer delete(buffer)
	changes := op.changes
	op.changes = nil
	defer delete(changes)
	#reverse for current in changes {
		change := current
		if sync.atomic_load(&op.cancel) {append(&op.changes, change); continue}
		defer file_progress_advance(op)
		moved := op.kind == .Rename || op.kind == .Move
		from := to_trash || moved && op.history == .Redo ? change.path : change.alternate
		err := file_change_check(change, from)
		if err == nil {
			if to_trash {
				next: File_Change
				err = trash_file(from, op.trash_home, mounts[:], &next)
				if err == nil {file_change_destroy(change); change = next}
			} else {
				target := moved && op.history == .Redo ? change.alternate : change.path
				if op.kind == .Rename {
					err = file_rename_new(from, target)
				} else if op.kind == .Move {
					next: File_Change
					next, err = file_move_path(op, from, target, &buffer)
					if err == nil {
						change.device, change.inode = next.device, next.inode
						file_change_destroy(next)
					}
				} else {
					err = trash_restore(change)
				}
				if err == nil && !moved {delete(change.trash_info); change.trash_info = ""}
			}
		}
		if err !=
		   nil {file_operation_failed(op, change.path, err); append(&op.changes, change)} else {append(&op.applied, change)}
		free_all(context.temp_allocator)
	}
}
