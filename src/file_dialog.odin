package main

import clay "../vendor/clay"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import ttf "vendor:sdl3/ttf"

// Shift lowercase button labels up so the x-height sits at the visual center.
button_optical_pad_bottom :: proc(font: ^ttf.Font, scale: f32) -> u16 {
	when ODIN_OS == .Linux {
		if font == nil {return 0}
		height := f32(ttf.GetFontHeight(font))
		ascent := f32(ttf.GetFontAscent(font))
		maxy: i32
		if !ttf.GetGlyphMetrics(font, 'x', nil, nil, nil, &maxy, nil) || maxy <= 0 {
			return u16(math.round(2 * scale))
		}
		shift := (ascent - f32(maxy) / 2) - height / 2
		return u16(max(0, math.round(2 * shift)))
	} else {
		_ = font
		return u16(math.round(2 * scale))
	}
}

file_dialog_box :: proc(g: Geometry, mode: Edit_Mode = .Rename) -> clay.BoundingBox {
	width, height :=
		min(480 * g.scale, g.width - 32 * g.scale), g.row + g.header - g.tabs + 28 * g.scale
	if mode == .Compress || mode == .Password {height += g.row}
	if mode == .Compress {height += 8 * g.scale}
	if mode == .Delete_Confirm {
		width = min(320 * g.scale, g.width - 32 * g.scale)
		height = 3 * g.row + 44 * g.scale
	}
	width += 2
	height += 2
	return {(g.width - width) / 2, (g.height - height) / 2, width, height}
}

file_delete_dialog_start :: proc(b: ^Browser) {
	if len(b.transfers) > 0 || len(b.marks) == 0 || b.storage == nil {return}
	sources := selection_paths(b)
	if len(sources) == 0 {file_paths_destroy(sources); return}
	search_end(b)
	edit := &b.header.edit
	path_edit_end(edit)
	edit.mode = .Delete_Confirm
	edit.source = strings.clone(b.path)
	edit.sources = sources
	edit.active = true
	b.menu.active, b.places.focused, b.drag = false, false, {}
	browser_message(b, "")
}

file_dialog_start :: proc(b: ^Browser, rename: bool) {
	if len(b.transfers) > 0 || b.path == TRASH_PATH {return}
	if rename && len(b.marks) != 1 {browser_message(b, "select one item to rename"); return}
	search_end(b)
	edit := &b.header.edit
	path_edit_end(edit)
	edit.mode = rename ? .Rename : .New_Folder
	if rename {
		entry := b.entries[selection_sole(b)]
		edit.source = strings.clone(entry.fullpath)
		path_edit_init(b, entry.name)
		end := len(entry.name)
		if entry.type != .Directory {
			if dot := strings.last_index_byte(entry.name, '.'); dot > 0 {end = dot}
		}
		edit.text.selection = {0, end}
	} else {
		edit.source = strings.clone(b.path)
		path_edit_init(b, "new folder")
		edit.text.selection = {0, len("new folder")}
	}
	edit.active = true
	path_edit_caret_reset(edit)
	b.menu.active, b.places.focused, b.drag = false, false, {}
	browser_message(b, "")
}

file_dialog_submit :: proc(b: ^Browser) {
	edit := &b.header.edit
	if edit.waiting != nil {return}
	if edit.mode == .Password {archive_dialog_submit(b); return}
	if edit.mode == .Delete_Confirm {
		if b.storage == nil {browser_message(b, "file operations are unavailable"); return}
		op := new(File_Operation)
		op.kind = .Delete
		op.target = strings.clone(edit.source)
		op.sources, edit.sources = edit.sources, nil
		if edit.source == TRASH_PATH {
			for source in op.sources {
				if record, ok := b.trash_records[source]; ok {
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
				} else {
					append(&op.restores, File_Change{})
				}
			}
		}
		if file_operation_launch(b, op) {
			edit.waiting = op
		} else {
			edit.sources, op.sources = op.sources, nil
			file_operation_destroy(op)
		}
		return
	}
	name := strings.to_string(edit.buffer)
	if name == "" || name == "." || name == ".." || strings.contains_any(name, "/\r\n\x00") {
		browser_message(b, "enter a name without slashes")
		return
	}
	if edit.mode == .Compress {archive_dialog_submit(b); return}
	if edit.mode == .Rename {
		_, old := os.split_path(edit.source)
		if name == old {path_edit_end(edit); return}
	}
	if b.storage == nil {browser_message(b, "file operations are unavailable"); return}
	parent := edit.source
	if edit.mode == .Rename {parent, _ = os.split_path(edit.source)}
	op := new(File_Operation)
	op.kind = edit.mode == .Rename ? .Rename : .New_Folder
	op.target = strings.clone(strings.trim_suffix(parent, "/"))
	if op.target == "" {op.target = strings.clone("/")}
	op.destination = fmt.aprintf("%s/%s", strings.trim_suffix(parent, "/"), name)
	append(&op.sources, strings.clone(edit.source))
	if file_operation_launch(b, op) {edit.waiting = op} else {file_operation_destroy(op)}
}

file_dialog_layout :: proc(b: ^Browser, g: Geometry, p: ^Painter) {
	edit := &b.header.edit
	if !edit.active || !edit_is_dialog(edit.mode) {return}
	box := file_dialog_box(g, edit.mode)
	popup_shadow_layout(box, g.scale, p)
	pad := edit.mode == .Delete_Confirm ? 16 * g.scale : 12 * g.scale
	if clay.UI(clay.ID("file-dialog"))(
	{
		layout = {
			sizing = {clay.SizingFixed(box.width), clay.SizingFixed(box.height)},
			padding = clay.PaddingAll(1),
		},
		floating = {attachTo = .Root, offset = {box.x, box.y}, zIndex = 5},
		backgroundColor = theme.border,
		cornerRadius = clay.CornerRadiusAll(10 * g.scale + 1),
	},
	) {
		if clay.UI()(
		{
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingGrow()},
				padding = clay.PaddingAll(u16(pad)),
				layoutDirection = .TopToBottom,
			},
			backgroundColor = theme.panel,
			cornerRadius = clay.CornerRadiusAll(10 * g.scale),
		},
		) {
			if edit.mode == .Delete_Confirm {
				detail :=
					len(edit.sources) == 1 ? fmt.tprintf("%s cannot be recovered.", os.base(edit.sources[0])) : fmt.tprintf("%d items cannot be recovered.", len(edit.sources))
				if clay.UI()(
				{
					layout = {
						sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)},
						childAlignment = {x = .Center, y = .Center},
					},
				},
				) {label("permanently delete?", theme.text, g.font_size)}
				if clay.UI()(
				{
					layout = {
						sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)},
						childAlignment = {x = .Center, y = .Center},
					},
				},
				) {label(fit_label(p.font, detail, box.width - 2 * pad, middle = true), theme.muted, g.font_size)}
			} else {
				if edit.mode == .Password {
					if clay.UI()(
					{
						layout = {
							sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)},
							childAlignment = {y = .Center},
						},
					},
					) {label(fit_label(p.font, fmt.tprintf("password: %s", os.base(edit.source)), box.width - 2 * pad, middle = true), theme.text, g.font_size)}
				}
				path_edit_layout(b, g, p)
			}
			if edit.mode == .Compress {
				if clay.UI()(
				{layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(8 * g.scale)}}},
				) {}
				archive_format_layout(b, g, p)
			}
			if clay.UI()(
			{layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(12 * g.scale)}}},
			) {}
			submit := "create"
			switch {
			case edit.waiting != nil:
				submit = "working…"
			case edit.mode == .Password:
				submit = "extract"
			case edit.mode == .Rename:
				submit = "rename"
			case edit.mode == .Delete_Confirm:
				submit = "delete"
			}
			confirm := edit.mode == .Delete_Confirm
			if clay.UI()(
			{
				layout = {
					sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)},
					childAlignment = {x = confirm ? .Center : .Right},
					childGap = u16(8 * g.scale),
				},
			},
			) {
				for i in 0 ..< 2 {
					id := clay.ID(i == 0 ? "file-dialog-cancel" : "file-dialog-submit")
					destructive := confirm && i == 1
					primary := !confirm && i == 1
					base :=
						destructive ? theme.destructive : (primary ? theme.primary : theme.inactive_selection)
					text_color :=
						destructive ? theme.destructive_text : (primary ? theme.primary_text : theme.text)
					if clay.UI(id)(
					{
						layout = {
							sizing = {
								confirm ? clay.SizingGrow() : clay.SizingFixed(88 * g.scale),
								clay.SizingGrow(),
							},
							padding = {bottom = button_optical_pad_bottom(p.font, g.scale)},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = hover_color(b, id, base),
						cornerRadius = clay.CornerRadiusAll(6 * g.scale),
					},
					) {
						label(i == 0 ? "cancel" : submit, text_color, g.font_size)
					}
				}
			}
		}
	}
}
