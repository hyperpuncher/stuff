#+build wasi
package main

// The browser demo runs the desktop UI over an in-memory folder tree. Each page
// load gets its own copy, so visitors can copy, rename, trash, and undo freely.
// Operations reuse the shared launch, progress, history, and apply code. Only
// the work that the Linux worker does on disk is replaced here.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import sdl "vendor:sdl3"

foreign import demo_js "demo"

@(default_calling_convention = "c")
foreign demo_js {
	// Returns the texture once the page has decoded the image, else nil.
	demo_preview :: proc(name: [^]u8, length: int) -> ^sdl.Texture ---
}

// A non-nil service pointer tells the shared UI that the feature is available.
Storage :: struct {
	ready: bool,
}
Watch_Service :: struct {}
Size_Service :: struct {
	ready: bool,
}
Preview_Service :: struct {
	ready: bool,
}

File_Drag :: struct {
	source:                           rawptr,
	paths:                            [dynamic]string,
	clicked, target:                  string,
	target_id:                        u32,
	icon_kind:                        Icon,
	press_x, press_y, x, y:           f32,
	pressed, armed, collapse, toggle: bool,
	receiving:                        bool,
}

Storage_Result :: struct {
	kind:     enum {
		Progress,
	},
	files:    ^File_Operation,
	progress: File_Progress,
}

storage_path :: proc(s: ^Storage, path: string) {}
storage_visible :: proc(s: ^Storage, visible: bool) {}
storage_refresh :: proc(s: ^Storage) {}
storage_submit :: proc(s: ^Storage, op: ^Disk_Operation) {}
storage_publish :: proc(s: ^Storage, result: Storage_Result) {}
storage_destroy :: proc(s: ^Storage) {}

watch_sync :: proc(b: ^Browser, refresh := false) {}
watch_refresh :: proc(w: ^Watch_Service, reset := false) {}
watch_destroy :: proc(w: ^Watch_Service) {}

entry_is_directory :: proc(entry: os.File_Info) -> bool {return entry.type == .Directory}
trash_home_path :: proc() -> string {return strings.clone("/home/user/.local/share/Trash")}
file_open_destroy :: proc(b: ^Browser) {}

KIB :: i64(1024)
MIB :: 1024 * KIB
GIB :: 1024 * MIB
TIB :: 1024 * GIB
DEMO_DISK :: 2 * TIB
DEMO_HOME :: "/home/user"
DEMO_TRASH :: "trash:/"

Demo_Node :: struct {
	path:        string, // Owned.
	size:        i64,
	modified:    time.Time,
	inode:       u64,
	folder:      bool,
	image, note: string, // Static.
}

// Copies and extractions take time in proportion to their size, so the
// transfer rows and their cancel buttons are visible.
Demo_Job :: struct {
	op:              ^File_Operation,
	start, duration: u64,
}

Demo :: struct {
	nodes:      [dynamic]Demo_Node,
	origins:    map[string]string, // Trashed path to original path; both owned.
	jobs:       [dynamic]Demo_Job,
	used:       i64,
	next_inode: u64,
	next_trash: int,
}

demo: Demo

demo_add :: proc(
	path: string,
	folder: bool,
	size: i64 = 0,
	modified: time.Time = {},
	image := "",
	note := "",
) {
	demo.next_inode += 1
	append(
		&demo.nodes,
		Demo_Node {
			path = strings.clone(path),
			size = size,
			modified = modified == {} ? time.now() : modified,
			inode = demo.next_inode,
			folder = folder,
			image = image,
			note = note,
		},
	)
}

demo_find :: proc(path: string) -> int {
	for node, i in demo.nodes {if node.path == path {return i}}
	return -1
}

demo_bytes :: proc(root: string) -> (total: i64) {
	for node in demo.nodes {if !node.folder && path_contains(root, node.path) {total += node.size}}
	return
}

demo_parent_exists :: proc(path: string) -> bool {
	if strings.has_prefix(path, DEMO_TRASH) {return true}
	parent, _ := os.split_path(path)
	if parent == "" || parent == "/" {return true}
	index := demo_find(parent)
	return index >= 0 && demo.nodes[index].folder
}

// Renames a node and everything below it.
demo_move :: proc(from, to: string) -> os.Error {
	if demo_find(from) < 0 {return .Not_Exist}
	if demo_find(to) >= 0 {return .Exist}
	if path_contains(from, to) || !demo_parent_exists(to) {return .Invalid_Path}
	for &node in demo.nodes {
		if !path_contains(from, node.path) {continue}
		moved := strings.concatenate({to, node.path[len(from):]})
		delete(node.path)
		node.path = moved
	}
	return nil
}

demo_copy :: proc(from, to: string) {
	count := len(demo.nodes)
	for i in 0 ..< count {
		node := demo.nodes[i]
		if !path_contains(from, node.path) {continue}
		path := strings.concatenate({to, node.path[len(from):]}, context.temp_allocator)
		demo_add(path, node.folder, node.size, image = node.image, note = node.note)
	}
}

demo_remove :: proc(root: string) {
	kept := 0
	for node in demo.nodes {
		if path_contains(root, node.path) {delete(node.path); continue}
		demo.nodes[kept] = node
		kept += 1
	}
	resize(&demo.nodes, kept)
}

demo_capture :: proc(path: string) -> (change: File_Change, err: os.Error) {
	index := demo_find(path)
	if index < 0 {return {}, .Not_Exist}
	return {path = strings.clone(path), device = 1, inode = u128(demo.nodes[index].inode)}, nil
}

demo_check :: proc(change: File_Change, path: string) -> os.Error {
	index := demo_find(path)
	if index < 0 {return .Not_Exist}
	if u128(demo.nodes[index].inode) != change.inode {return .Invalid_File}
	return nil
}

demo_trash :: proc(path: string, change: ^File_Change) -> os.Error {
	if path_contains(path, DEMO_HOME) {return .Invalid_Path}
	index := demo_find(path)
	if index < 0 {return .Not_Exist}
	demo.next_trash += 1
	alternate := fmt.aprintf("%s%d/%s", DEMO_TRASH, demo.next_trash, os.base(path))
	if err := demo_move(path, alternate); err != nil {delete(alternate); return err}
	demo.origins[alternate] = strings.clone(path)
	change^ = {
		path      = strings.clone(path),
		alternate = strings.clone(alternate),
		device    = 1,
		inode     = u128(demo.nodes[index].inode),
	}
	return nil
}

demo_restore :: proc(change: File_Change) -> os.Error {
	demo_move(change.alternate, change.path) or_return
	key, origin := delete_key(&demo.origins, change.alternate)
	delete(key)
	delete(origin)
	return nil
}

demo_copy_into :: proc(op: ^File_Operation, source: string) -> os.Error {
	index := demo_find(source)
	if index < 0 {return .Not_Exist}
	if path_contains(source, op.target) {return .Invalid_Path}
	size := demo_bytes(source)
	if size > DEMO_DISK - demo.used {
		op.failed += 1
		if op.error == "" {op.error = fmt.aprintf("%s: no space left on device", os.base(source))}
		return nil
	}
	name := os.base(source)
	stem, ext := name, ""
	if !demo.nodes[index].folder {
		if dot := strings.last_index_byte(name, '.'); dot > 0 {stem, ext = name[:dot], name[dot:]}
	}
	for i := 0;; i += 1 {
		base := name
		if i == 1 {base = fmt.tprintf("%s (copy)%s", stem, ext)}
		if i > 1 {base = fmt.tprintf("%s (copy %d)%s", stem, i, ext)}
		target := fmt.tprintf("%s/%s", strings.trim_suffix(op.target, "/"), base)
		if demo_find(target) >= 0 {continue}
		demo_copy(source, target)
		demo.used += size
		append(&op.changes, demo_capture(target) or_return)
		return nil
	}
}

demo_extract :: proc(op: ^File_Operation, source: string) -> os.Error {
	if demo_find(source) < 0 {return .Not_Exist}
	stem, _ := archive_stem(os.base(source))
	if stem == "" {stem = "archive"}
	folder: string
	for index := 0;; index += 1 {
		name := index > 0 ? fmt.tprintf("%s (%d)", stem, index + 1) : stem
		folder = fmt.tprintf("%s/%s", strings.trim_suffix(op.target, "/"), name)
		if demo_find(folder) < 0 {break}
	}
	demo_add(folder, true)
	contents := demo_archive(os.base(source))
	for item in contents {
		demo_add(
			fmt.tprintf("%s/%s", folder, item.path),
			false,
			item.size,
			image = item.image,
			note = item.note,
		)
		demo.used += item.size
	}
	append(&op.changes, demo_capture(folder) or_return)
	return nil
}

demo_record :: proc(op: ^File_Operation) {
	if op.kind == .Compress {
		size: i64
		for source in op.sources {size += demo_bytes(source)}
		err: os.Error = .Exist
		if demo_find(op.destination) < 0 {
			demo_add(op.destination, false, max(22, size * 2 / 5))
			demo.used += max(22, size * 2 / 5)
			change: File_Change
			change, err = demo_capture(op.destination)
			if err == nil {append(&op.changes, change)}
		}
		if err != nil {file_operation_failed(op, op.destination, err)}
		return
	}
	for source, index in op.sources {
		err: os.Error
		switch op.kind {
		case .Copy:
			err = demo_copy_into(op, source)
		case .Move:
			parent, name := os.split_path(source)
			if strings.trim_suffix(parent, "/") != strings.trim_suffix(op.target, "/") {
				destination :=
					op.target == "/" ? fmt.aprintf("/%s", name) : fmt.aprintf("%s/%s", op.target, name)
				defer delete(destination)
				before := demo_find(source)
				err = demo_move(source, destination)
				if err == nil {
					append(
						&op.changes,
						File_Change {
							path = strings.clone(source),
							alternate = strings.clone(destination),
							device = 1,
							inode = u128(demo.nodes[before].inode),
						},
					)
				}
			}
		case .Extract:
			err = demo_extract(op, source)
		case .Trash:
			change: File_Change
			err = demo_trash(source, &change)
			if err == nil {append(&op.changes, change)}
		case .Delete:
			demo.used -= demo_bytes(source)
			demo_remove(source)
			if original, ok := demo.origins[source]; ok {
				delete_key(&demo.origins, source)
				delete(original)
			}
			append(&op.applied, File_Change{path = strings.clone(source)})
		case .Rename:
			before := demo_find(source)
			err = demo_move(source, op.destination)
			if err == nil {
				append(
					&op.changes,
					File_Change {
						path = strings.clone(source),
						alternate = strings.clone(op.destination),
						device = 1,
						inode = u128(demo.nodes[before].inode),
					},
				)
			}
		case .New_Folder:
			err = demo_find(op.destination) >= 0 ? .Exist : nil
			if err == nil {
				demo_add(op.destination, true)
				append(&op.changes, demo_capture(op.destination) or_else File_Change{})
			}
		case .Restore:
			record := op.restores[index]
			err = demo_check(record, source)
			if err == nil {err = demo_restore(record)}
			if err == nil {
				append(
					&op.changes,
					File_Change {
						path = strings.clone(record.path),
						device = 1,
						inode = record.inode,
					},
				)
			}
		case .Compress, .List_Trash, .Empty_Trash, .Open_With:
		}
		if err != nil {file_operation_failed(op, source, err)}
	}
}

// Mirrors file_history_run: undo moves created items to the trash and brings
// trashed items back; rename swaps the two names.
demo_history :: proc(op: ^File_Operation) {
	to_trash := file_history_to_trash(op)
	changes := op.changes
	op.changes = nil
	defer delete(changes)
	#reverse for current in changes {
		change := current
		moved := op.kind == .Rename || op.kind == .Move
		from := to_trash || moved && op.history == .Redo ? change.path : change.alternate
		err := demo_check(change, from)
		if err == nil {
			if to_trash {
				next: File_Change
				err = demo_trash(from, &next)
				if err == nil {file_change_destroy(change); change = next}
			} else if moved {
				err = demo_move(from, op.history == .Redo ? change.alternate : change.path)
			} else {err = demo_restore(change)}
		}
		if err != nil {
			file_operation_failed(op, change.path, err)
			append(&op.changes, change)
		} else {append(&op.applied, change)}
	}
}

demo_trash_list :: proc(op: ^File_Operation) {
	op.records = make(map[string]File_Change)
	for node in demo.nodes {
		original, trashed := demo.origins[node.path]
		if !trashed {continue}
		record := File_Change {
			path      = strings.clone(original),
			alternate = strings.clone(node.path),
			device    = 1,
			inode     = u128(node.inode),
		}
		op.records[record.alternate] = record
		append(
			&op.listed,
			os.File_Info {
				fullpath = strings.clone(node.path),
				name = os.base(record.path),
				size = node.size,
				type = node.folder ? .Directory : .Regular,
				modification_time = node.modified,
				device = 1,
				inode = u128(node.inode),
			},
		)
	}
}

demo_run :: proc(op: ^File_Operation) {
	#partial switch op.kind {
	case .List_Trash:
		demo_trash_list(op)
	case .Empty_Trash:
		for trashed, original in demo.origins {
			demo.used -= demo_bytes(trashed)
			demo_remove(trashed)
			delete(trashed)
			delete(original)
		}
		clear(&demo.origins)
		append(&op.applied, File_Change{path = strings.clone(DEMO_TRASH)})
	case .Open_With:
		op.error = fmt.aprintf("the desktop would ask which app opens %s", os.base(op.sources[0]))
	case:
		if op.history == .Record {demo_record(op)} else {demo_history(op)}
	}
}

file_operation_spawn :: proc(op: ^File_Operation) -> bool {
	duration: u64
	if op.history == .Record && op.kind in (File_Action_Set{.Copy, .Compress, .Extract}) {
		bytes: i64
		for source in op.sources {bytes += demo_bytes(source)}
		duration = u64(clamp(400 + bytes / (256 * MIB), 400, 3000))
	}
	if op.kind == .Empty_Trash {duration = 300}
	append(&demo.jobs, Demo_Job{op, sdl.GetTicks(), duration})
	return true
}

file_operation_stop :: proc(op: ^File_Operation) {
	for job, i in demo.jobs {if job.op == op {ordered_remove(&demo.jobs, i); break}}
}

// Finishes due jobs through the same apply path as a desktop worker result.
demo_poll :: proc(b: ^Browser) -> (changed: bool) {
	now := sdl.GetTicks()
	for i := 0; i < len(demo.jobs); {
		job := demo.jobs[i]
		cancelled := sync.atomic_load(&job.op.cancel)
		if !cancelled && now < job.start + job.duration {
			for &transfer in b.transfers {
				if transfer.op == job.op {
					transfer.progress = {.Working, now - job.start, job.duration}
				}
			}
			changed = true
			i += 1
			continue
		}
		ordered_remove(&demo.jobs, i)
		if !cancelled {demo_run(job.op)}
		_ = file_operation_apply(b, job.op)
		file_operation_destroy(job.op)
		changed = true
	}
	return
}

trash_view_request :: proc(b: ^Browser) -> bool {
	if b.pending_trash != nil {b.trash_requested = true; return true}
	op := new(File_Operation)
	op.kind, op.storage, op.allocator = .List_Trash, b.storage, context.allocator
	b.pending_trash = op
	b.trash_requested = false
	return file_operation_spawn(op)
}

size_cancel :: proc(b: ^Browser) {b.size_generation += 1}
size_destroy :: proc(s: ^Size_Service) {}

// Totals are instant here, so every listed folder gets one.
size_request_visible :: proc(b: ^Browser, rows: int) {
	if b.size_service == nil || b.path == "" || b.path == TRASH_PATH {return}
	changed := false
	for source in b.visible {
		entry := b.entries[source]
		if entry.type != .Directory {continue}
		cached, exists := b.sizes[entry.fullpath]
		if exists && cached.state == .Known {continue}
		cached = {
			state = .Known,
			bytes = demo_bytes(entry.fullpath),
		}
		if exists {b.sizes[entry.fullpath] = cached} else {b.sizes[strings.clone(entry.fullpath)] = cached}
		changed = true
	}
	if changed && b.sort_column == .Size {browser_sort(b)}
}

preview_pending :: proc(s: ^Preview_Service) -> bool {return false}

preview_texture :: proc(s: ^Preview_Service, path: string) -> ^sdl.Texture {
	index := demo_find(path)
	if s == nil || index < 0 {return nil}
	node := demo.nodes[index]
	info := os.File_Info {
		name = os.base(path),
		size = node.size,
		type = node.folder ? .Directory : .Regular,
	}
	if node.image == "" || !preview_supported(info) {return nil}
	return demo_preview(raw_data(node.image), len(node.image))
}

open_terminal :: proc(b: ^Browser, dir: string) {
	browser_message(b, fmt.tprintf("the desktop would open a terminal in %s", dir))
}

file_open :: proc(b: ^Browser, path: string) {
	browser_message(b, "")
	index := demo_find(path)
	if index < 0 {
		browser_message(b, fmt.tprintf("cannot open %s: file does not exist", os.base(path)))
		return
	}
	if _, archive := archive_stem(os.base(path)); archive {
		parent, _ := os.split_path(path)
		archive_extract_start(b, path, parent)
		return
	}
	node := demo.nodes[index]
	if node.note != "" {browser_message(b, node.note); return}
	app := "default app"
	switch strings.to_lower(os.ext(path), context.temp_allocator) {
	case ".md", ".txt", ".odin", ".sh", ".html", ".js", ".patch", ".log", "":
		app = "text editor"
	case ".pdf":
		app = "document viewer"
	case ".ods", ".odt":
		app = "office suite"
	case ".png", ".jpg", ".svg", ".webp":
		app = "image viewer"
	case ".flac", ".opus", ".mp3", ".wav":
		app = "music player"
	case ".mp4", ".mkv":
		app = "video player"
	}
	browser_message(b, fmt.tprintf("opening %s in the %s", os.base(path), app))
}

// Drags stay inside the page: the pointer moves over drop targets and a
// release copies there, like a drop from another window on the desktop.
drag_source_begin :: proc(d: ^File_Drag) -> rawptr {
	d.receiving = true
	return d
}

file_drop_action :: proc(paths: []string, target: string) -> File_Action {return .Move}

file_drop_input :: proc(b: ^Browser, event: ^sdl.Event, g: Geometry) -> bool {
	d := b.file_drag
	if d == nil || d.source == nil {return false}
	finish := false
	#partial switch event.type {
	case .MOUSE_MOTION:
		d.x, d.y = event.motion.x, event.motion.y
		drag_destination_update(b, g, d.x, d.y)
	case .MOUSE_BUTTON_UP:
		if d.target != "" {
			paths := d.paths
			d.paths = nil
			file_drop_start(b, paths, d.target)
		}
		finish = true
	case .KEY_DOWN:
		finish = event.key.key == sdl.K_ESCAPE
	case .WINDOW_FOCUS_LOST, .WINDOW_MOUSE_LEAVE:
		finish = true
	case .MOUSE_BUTTON_DOWN, .MOUSE_WHEEL, .TEXT_INPUT:
	case:
		return false
	}
	if finish {
		delete(d.target)
		d.target, d.target_id = "", 0
		d.source, d.receiving = nil, false
		file_drag_disarm(d)
	}
	return true
}

folder_canonical :: proc(path: string) -> (canonical: string, err: os.Error) {
	clean := path == "/" ? "/" : strings.trim_suffix(path, "/")
	if clean != "/" {
		index := demo_find(clean)
		if index < 0 {return "", .Not_Exist}
		if !demo.nodes[index].folder {return "", .Invalid_Dir}
	}
	return strings.clone(clean), nil
}

folder_read :: proc(
	path: string,
) -> (
	absolute: string,
	entries: []os.File_Info,
	device: u64,
	err: os.Error,
) {
	absolute = folder_canonical(path) or_return
	prefix := absolute == "/" ? "/" : strings.concatenate({absolute, "/"}, context.temp_allocator)
	listed := make([dynamic]os.File_Info)
	for node in demo.nodes {
		if !strings.has_prefix(node.path, prefix) ||
		   strings.index_byte(node.path[len(prefix):], '/') >= 0 {continue}
		fullpath := strings.clone(node.path)
		append(
			&listed,
			os.File_Info {
				fullpath = fullpath,
				name = fullpath[len(prefix):],
				size = node.folder ? 0 : node.size,
				type = node.folder ? .Directory : .Regular,
				modification_time = node.modified,
				device = 1,
				inode = u128(node.inode),
			},
		)
	}
	return absolute, listed[:], 1, nil
}

demo_space :: proc() -> Space_Info {
	return {available = max(0, DEMO_DISK - demo.used), total = DEMO_DISK, valid = true}
}

// The fake home folder. Folders end with '/'. Paths are relative to the home
// folder, ages are minutes before the page loaded, and unix is a fixed time.
Demo_Item :: struct {
	path:  string,
	size:  i64,
	age:   i64,
	unix:  i64,
	image: string, // Preview asset in web/demo.
	note:  string, // Status message when opened.
}

@(rodata)
DEMO_ITEMS := [?]Demo_Item {
	{path = "Desktop/", age = 90},
	{path = "Documents/", age = 300},
	{path = "Documents/notes.md", size = 4_312, age = 45},
	{
		path = "Documents/TODO.txt",
		size = 2_048,
		unix = 1_552_000_000,
		note = "TODO.txt: still on the list since 2019",
	},
	{
		path = "Documents/time_capsule.txt",
		size = 1_337,
		unix = 2_147_483_647,
		note = "time_capsule.txt: do not open until 2038-01-19 03:14:07 utc",
	},
	{
		path = "Documents/how_to_exit_vim.txt",
		size = 42,
		age = 525_600,
		note = "how_to_exit_vim.txt: you are in vim now. good luck",
	},
	{path = "Documents/its_always_dns.md", size = 2_600, age = 4_000},
	{
		path = "Documents/passwords.txt",
		size = 4_096,
		age = 9_000,
		note = "passwords.txt: nice try",
	},
	{path = "Documents/budget_2026.ods", size = 38_912, age = 9_600},
	{path = "Documents/resume_v14.pdf", size = 226_048, age = 2_880},
	{
		path = "Documents/meeting_notes_that_could_have_been_an_email_final_FINAL_v3_use_this_one.pdf",
		size = 734_003,
		age = 1_500,
	},
	{path = "Downloads/", age = 20},
	{path = "Downloads/stuff-0.5.0.tar.zst", size = 4_718_592, age = 20},
	{path = "Downloads/more_ram.zip", size = 1_258_291, age = 60},
	{path = "Downloads/do_not_open.zip", size = 666, age = 6_000},
	{
		path = "Downloads/install.sh",
		size = 2_150,
		age = 45,
		note = "install.sh: read install scripts before you run them. good habit",
	},
	{path = "Downloads/wallpaper.png", size = 3_407_872, age = 200, image = "wallpaper.webp"},
	{path = "Music/", age = 7_000},
	{path = "Music/lofi_beats_to_rename_files_to.flac", size = 41_943_040, age = 7_000},
	{path = "Music/dial_up_modem_remix.opus", size = 5_242_880, age = 8_000},
	{path = "Music/elevator_music_while_compiling.flac", size = 66_060_288, age = 12_000},
	{path = "Pictures/", age = 600},
	{path = "Pictures/rubber_duck.jpg", size = 2_516_582, age = 30, image = "rubber_duck.webp"},
	{
		path = "Pictures/cat_on_keyboard.jpg",
		size = 3_250_585,
		age = 75,
		image = "cat_on_keyboard.webp",
	},
	{path = "Pictures/this_is_fine.png", size = 1_887_436, age = 120, image = "this_is_fine.webp"},
	{
		path = "Pictures/works_on_my_machine.png",
		size = 912_384,
		age = 400,
		image = "works_on_my_machine.webp",
	},
	{path = "Pictures/it_was_dns.png", size = 700_416, age = 900, image = "it_is_always_dns.webp"},
	{
		path = "Pictures/merge_conflict.jpg",
		size = 2_831_155,
		age = 1_300,
		image = "merge_conflict.webp",
	},
	{
		path = "Pictures/friday_deploy.png",
		size = 1_572_864,
		age = 2_000,
		image = "friday_deploy.webp",
	},
	{
		path = "Pictures/ten_thousand_tabs.png",
		size = 1_363_148,
		age = 2_500,
		image = "ten_thousand_tabs.webp",
	},
	{
		path = "Pictures/coffee_driven_development.jpg",
		size = 2_202_009,
		age = 3_000,
		image = "coffee_driven_development.webp",
	},
	{
		path = "Pictures/server_room_campfire.jpg",
		size = 2_726_297,
		age = 4_400,
		image = "server_room_campfire.webp",
	},
	{
		path = "Pictures/gerald_the_houseplant.jpg",
		size = 1_992_294,
		age = 5_000,
		image = "gerald_the_houseplant.webp",
	},
	{path = "Pictures/vacation/", age = 800},
	{path = "Pictures/vacation/beach.jpg", size = 3_145_728, age = 800, image = "beach.webp"},
	{
		path = "Pictures/vacation/mountains.jpg",
		size = 2_936_012,
		age = 810,
		image = "mountains.webp",
	},
	{path = "Pictures/vacation/sunset.jpg", size = 4_823_449, age = 820, image = "sunset.webp"},
	{path = "Pictures/camera_roll/", age = 35},
	{path = "Videos/", age = 4_000},
	{
		path = "Videos/definitely_not_a_rickroll.mp4",
		size = 52_428_800,
		age = 4_000,
		note = "never gonna give you up",
	},
	{
		path = "Videos/bug_that_only_happens_during_demos.mp4",
		size = 31_457_280,
		age = 4_500,
		note = "cannot reproduce",
	},
	{path = "projects/", age = 60},
	{path = "projects/stuff/", age = 60},
	{path = "projects/stuff/main.odin", size = 11_195, age = 60},
	{path = "projects/stuff/render.odin", size = 20_495, age = 75},
	{path = "projects/stuff/browser.odin", size = 15_195, age = 80},
	{path = "projects/stuff/grid.odin", size = 5_469, age = 95},
	{path = "projects/stuff/table.odin", size = 12_921, age = 110},
	{path = "projects/stuff/web.odin", size = 24_000, age = 5},
	{path = "projects/stuff/justfile", size = 3_168, age = 300},
	{path = "projects/stuff/README.md", size = 817, age = 300},
	{path = "projects/stuff/LICENSE", size = 1_069, age = 90_000},
	{path = "projects/stuff/assets/", age = 900},
	{path = "projects/stuff/assets/stuff.svg", size = 977, age = 900, image = "stuff.svg"},
	{path = "projects/stuff/web/", age = 5},
	{
		path = "projects/stuff/web/stuff.wasm",
		size = 640_000,
		age = 5,
		note = "stuff.wasm: you are looking at it",
	},
	{path = "projects/hello_world/", age = 100_000},
	{path = "projects/hello_world/hello_world.odin", size = 80, age = 100_000},
	{path = "projects/website/", age = 2_000},
	{path = "projects/website/index.html", size = 1_024, age = 2_000},
	{path = "projects/website/node_modules/", age = 2_000},
	{path = "projects/website/node_modules/left-pad/", age = 2_000},
	{path = "projects/website/node_modules/left-pad/index.js", size = 456, age = 2_000},
	{path = "projects/website/node_modules/is-even/", age = 2_000},
	{path = "projects/website/node_modules/is-even/index.js", size = 98, age = 2_000},
	{path = "projects/website/node_modules/is-odd/", age = 2_000},
	{path = "projects/website/node_modules/is-odd/index.js", size = 112, age = 2_000},
	{
		path = "projects/website/node_modules/where_are_my_keys.jpg",
		size = 1_048_576,
		age = 2_000,
		image = "where_are_my_keys.webp",
	},
	{path = "projects/website/node_modules/.cache/", age = 2_000},
	{
		path = "projects/website/node_modules/.cache/everything_else.bin",
		size = 1_429_365_116_108,
		age = 2_000,
	},
	{
		path = ".plan",
		size = 61,
		age = 30,
		note = ".plan: 1. write a file manager 2. use the file manager",
	},
	{path = ".bashrc", size = 3_771, age = 200_000},
	{path = ".config/", age = 1_000},
	{path = ".config/stuff/", age = 1_000},
	{path = ".secret_level/", age = 10},
	{
		path = ".secret_level/easter_egg.txt",
		size = 64,
		age = 10,
		note = "easter_egg.txt: you found the hidden files. ctrl+h hides them again",
	},
}

// Items already in the trash, so restore and empty trash work right away.
@(rodata)
DEMO_TRASHED := [?]Demo_Item {
	{path = "Documents/final_v2_FINAL_really_final.odt", size = 48_128, age = 3_000},
	{path = "Documents/my_weekend_plans.txt", age = 10_000},
	{
		path = "Documents/it_was_not_dns.md",
		size = 1_900,
		age = 2_000,
		note = "it_was_not_dns.md: it was dns",
	},
	{path = "regrets/", age = 50_000},
	{path = "regrets/that_one_commit.patch", size = 9_216, age = 50_000},
	{path = "regrets/force_push.log", size = 512, age = 50_000},
}

@(rodata)
DEMO_ARCHIVE_DEFAULT := [?]Demo_Item{{path = "README.txt", size = 120}}

@(rodata)
DEMO_ARCHIVE_STUFF := [?]Demo_Item {
	{path = "stuff", size = 2_400_000, note = "stuff: you are already running it"},
	{path = "README.md", size = 817},
	{path = "LICENSE", size = 1_069},
}

@(rodata)
DEMO_ARCHIVE_RAM := [?]Demo_Item {
	{
		path = "64GiB_ddr5.ram",
		size = 64 * GIB,
		note = "64GiB_ddr5.ram: installing… just kidding",
	},
}

@(rodata)
DEMO_ARCHIVE_DO_NOT_OPEN := [?]Demo_Item {
	{path = "you_had_one_job.txt", size = 15, note = "you had one job"},
}

demo_archive :: proc(name: string) -> []Demo_Item {
	switch name {
	case "stuff-0.5.0.tar.zst":
		return DEMO_ARCHIVE_STUFF[:]
	case "more_ram.zip":
		return DEMO_ARCHIVE_RAM[:]
	case "do_not_open.zip":
		return DEMO_ARCHIVE_DO_NOT_OPEN[:]
	}
	return DEMO_ARCHIVE_DEFAULT[:]
}

@(rodata)
DEMO_PHOTOS := [?]string {
	"beach.webp",
	"mountains.webp",
	"sunset.webp",
	"cat_on_keyboard.webp",
	"rubber_duck.webp",
	"gerald_the_houseplant.webp",
}

demo_seed :: proc(root: string, item: Demo_Item, now: time.Time) {
	modified := time.time_add(now, -time.Duration(item.age) * time.Minute)
	if item.unix != 0 {modified = time.unix(item.unix, 0)}
	path := fmt.tprintf("%s/%s", root, strings.trim_suffix(item.path, "/"))
	demo_add(path, strings.has_suffix(item.path, "/"), item.size, modified, item.image, item.note)
	demo.used += item.size
}

demo_init :: proc() {
	now := time.now()
	demo.origins = make(map[string]string)
	demo_add("/home", true, modified = time.time_add(now, -90_000 * time.Minute))
	demo_add(DEMO_HOME, true, modified = time.time_add(now, -60 * time.Minute))
	for item in DEMO_ITEMS {demo_seed(DEMO_HOME, item, now)}
	// A big folder shows that scrolling and sorting stay fast.
	for i in 1 ..= 9_999 {
		demo_seed(
			DEMO_HOME,
			{
				path = fmt.tprintf("Pictures/camera_roll/IMG_%04d.jpg", i),
				size = 1_500_000 + i64(i * 7_919 % 3_000_000),
				age = 35 + i64(9_999 - i) * 37,
				image = DEMO_PHOTOS[i % len(DEMO_PHOTOS)],
			},
			now,
		)
	}
	hole := DEMO_HOME + "/rabbit_hole"
	demo_add(hole, true, modified = time.time_add(now, -999 * time.Minute))
	for _ in 0 ..< 12 {
		hole = fmt.tprintf("%s/deeper", hole)
		demo_add(hole, true, modified = time.time_add(now, -999 * time.Minute))
	}
	demo_seed(
		hole,
		{
			path = "you_found_it.txt",
			size = 33,
			age = 999,
			note = "you_found_it.txt: congrats. that was 12 folders deep",
		},
		now,
	)
	for item in DEMO_TRASHED {
		trimmed := strings.trim_suffix(item.path, "/")
		nested := false
		for folder in DEMO_TRASHED {
			nested ||=
				folder.path != item.path &&
				strings.has_suffix(folder.path, "/") &&
				strings.has_prefix(item.path, folder.path)
		}
		if nested {continue} 	// Seeded with its trashed folder.
		demo.next_trash += 1
		slot := fmt.tprintf("%s%d", DEMO_TRASH, demo.next_trash)
		top := item
		top.path = item.path[len(trimmed) - len(os.base(trimmed)):]
		demo_seed(slot, top, now)
		for child in DEMO_TRASHED {
			if child.path != item.path && strings.has_prefix(child.path, item.path) {
				demo_seed(slot, child, now)
			}
		}
		demo.origins[fmt.aprintf("%s/%s", slot, os.base(trimmed))] = fmt.aprintf(
			"%s/%s",
			DEMO_HOME,
			trimmed,
		)
	}
}
