package main

import clay "../vendor/clay"
import "core:math"
import sdl "vendor:sdl3"

Menu_Action :: enum {
	Open_With,
	Terminal,
	Cut,
	Copy,
	Copy_Path,
	Paste,
	Rename,
	New_Folder,
	Compress,
	Extract,
	Restore,
	Empty_Trash,
	Trash,
	Delete,
}

@(rodata)
MENU_ACTION_GROUPS := [Menu_Action]int {
	.Open_With   = 0,
	.Terminal    = 0,
	.Cut         = 1,
	.Copy        = 1,
	.Copy_Path   = 1,
	.Paste       = 1,
	.Rename      = 2,
	.New_Folder  = 2,
	.Compress    = 2,
	.Extract     = 2,
	.Restore     = 3,
	.Empty_Trash = 3,
	.Trash       = 3,
	.Delete      = 3,
}

menu_separator_height :: proc(scale: f32) -> f32 {
	return f32(u16(4 * scale)) * 2 + 1
}
MENU_ACTION_COUNT :: len([Menu_Action]bool{})

Context_Menu :: struct {
	active, paste, places: bool,
	x, y, width:           f32,
	selected, first:       int,
}

menu_visible :: proc(b: ^Browser, action: Menu_Action) -> bool {
	if b.menu.places {return action == .Empty_Trash}
	trash := b.path == TRASH_PATH
	selected := len(b.marks) > 0
	switch action {
	case .Cut, .Compress, .Trash:
		return !trash && selected
	case .Copy, .Copy_Path:
		return selected
	case .Paste:
		return !trash && !selected && b.menu.paste
	case .Rename:
		return !trash && len(b.marks) == 1
	case .New_Folder:
		return !trash
	case .Terminal:
		return !trash
	case .Open_With:
		index := selection_sole(b)
		return(
			!trash &&
			index >= 0 &&
			(b.entries[index].type == .Regular || b.entries[index].type == .Symlink) \
		)
	case .Extract:
		return archive_selection_can_extract(b)
	case .Restore, .Delete:
		return trash && selected
	case .Empty_Trash:
		return trash && !selected && len(b.visible) > 0
	}
	return false
}

menu_rows :: proc(b: ^Browser, g: Geometry) -> int {
	count := 0
	for action in Menu_Action {if menu_visible(b, action) {count += 1}}
	return min(
		count,
		max(1, int((g.height - 10 * g.scale - 3 * menu_separator_height(g.scale)) / g.row)),
	)
}

menu_separators :: proc(b: ^Browser, g: Geometry) -> int {
	rows := menu_rows(b, g)
	row, prev_group, seps := -1, -1, 0
	for action in Menu_Action {
		if !menu_visible(b, action) {continue}
		row += 1
		if row < b.menu.first || row >= b.menu.first + rows {continue}
		group := MENU_ACTION_GROUPS[action]
		if prev_group >= 0 && group != prev_group {seps += 1}
		prev_group = group
	}
	return seps
}

menu_reveal :: proc(b: ^Browser, g: Geometry) {
	count, selected := 0, 0
	for action in Menu_Action {
		if !menu_visible(b, action) {continue}
		if int(action) == b.menu.selected {selected = count}
		count += 1
	}
	rows := menu_rows(b, g)
	if b.menu.selected >= 0 {reveal_rows(&selected, &b.menu.first, count, rows)}
	b.menu.first = clamp(b.menu.first, 0, max(0, count - rows))
}

menu_box :: proc(b: ^Browser, g: Geometry) -> clay.BoundingBox {
	menu := b.menu
	width := menu.width + 2
	height :=
		f32(menu_rows(b, g)) * g.row +
		f32(menu_separators(b, g)) * menu_separator_height(g.scale) +
		f32(u16(4 * g.scale)) * 2 +
		2
	margin := 24 * g.scale
	vertical_margin := min(margin, max(0, (g.height - height) / 2))
	return {
		clamp(menu.x, margin, g.width - width - margin),
		clamp(menu.y, vertical_margin, g.height - height - vertical_margin),
		width,
		height,
	}
}

menu_enabled :: proc(b: ^Browser, action: Menu_Action) -> bool {
	if !menu_visible(b, action) {return false}
	if b.menu.places {return len(b.transfers) == 0 && b.pending_trash == nil}
	switch action {
	case .Rename, .New_Folder, .Open_With:
		return len(b.transfers) == 0
	case .Terminal:
		return true
	case .Cut, .Copy, .Copy_Path, .Compress, .Extract:
		return len(b.marks) > 0
	case .Paste:
		return b.menu.paste
	case .Trash, .Delete, .Restore:
		return len(b.marks) > 0 && len(b.transfers) == 0
	case .Empty_Trash:
		return len(b.visible) > 0 && len(b.transfers) == 0 && b.pending_trash == nil
	}
	unreachable() // menu_visible is checked first, so every case is enabled above.
}

menu_action_at :: proc(b: ^Browser, g: Geometry, x, y: f32) -> int {
	box := menu_box(b, g)
	pad := f32(u16(4 * g.scale)) + 1
	if x < box.x + pad || x >= box.x + box.width - pad {return -1}
	rows := menu_rows(b, g)
	sep_h := menu_separator_height(g.scale)
	cursor_y := box.y + pad
	row, prev_group := -1, -1
	for action in Menu_Action {
		if !menu_visible(b, action) {continue}
		row += 1
		if row < b.menu.first || row >= b.menu.first + rows {continue}
		group := MENU_ACTION_GROUPS[action]
		if prev_group >= 0 && group != prev_group {cursor_y += sep_h}
		prev_group = group
		if y >= cursor_y && y < cursor_y + g.row {return int(action)}
		cursor_y += g.row
	}
	return -1
}

menu_show :: proc(b: ^Browser, x, y: f32) {
	b.menu = {
		active   = true,
		x        = x,
		y        = y,
		selected = -1,
		width    = b.menu.width,
	}
}

menu_open :: proc(b: ^Browser, g: Geometry, x, y: f32) -> bool {
	if x < g.sidebar || x >= g.width || y < g.list_top || y >= list_bottom(g) {return false}
	row := item_at(g, x, y, b.first, len(b.visible))
	if row < 0 {selection_clear(b)} else if !b.marks[b.visible[row]] {selection_single(b, row)}
	b.places.focused = false
	b.drag = {}
	menu_show(b, x, y)
	b.menu.paste = file_clipboard_has_files()
	has_action := false
	for action in Menu_Action {if menu_visible(b, action) {has_action = true; break}}
	if !has_action {b.menu.active = false; return false}
	return true
}

// Right-clicking the trash place offers the only action that belongs to it.
menu_open_places :: proc(b: ^Browser, g: Geometry, x, y: f32) -> bool {
	if x < 0 || x >= g.sidebar {return false}
	index := row_at(places_geometry(g), y, b.places.first, len(b.places.entries))
	if index < 0 ||
	   b.places.entries[index].section ||
	   b.places.entries[index].path != TRASH_PATH {return false}
	menu_show(b, x, y)
	b.menu.places = true
	return true
}

menu_execute :: proc(b: ^Browser, action: Menu_Action) {
	enabled := menu_enabled(b, action)
	b.menu.active = false
	if !enabled {return}
	switch action {
	case .Cut:
		file_clipboard_copy(b, cut = true)
	case .Copy:
		file_clipboard_copy(b)
	case .Copy_Path:
		file_clipboard_copy_paths(b)
	case .Paste:
		file_operation_start(b, false)
	case .Rename, .New_Folder:
		file_dialog_start(b, action == .Rename)
	case .Terminal:
		dir := b.path
		if index := selection_sole(b); index >= 0 && b.entries[index].type == .Directory {
			dir = b.entries[index].fullpath
		}
		open_terminal(b, dir)
	case .Open_With:
		open_with_start(b)
	case .Compress:
		archive_dialog_start(b)
	case .Extract:
		archive_extract_selection(b)
	case .Restore:
		file_restore_start(b)
	case .Empty_Trash:
		trash_empty_start(b)
	case .Trash:
		file_operation_start(b, true)
	case .Delete:
		file_delete_dialog_start(b)
	}
}

menu_input :: proc(b: ^Browser, event: ^sdl.Event, g: Geometry) -> bool {
	if !b.menu.active {return false}
	#partial switch event.type {
	case .MOUSE_BUTTON_DOWN:
		row := menu_action_at(b, g, event.button.x, event.button.y)
		if event.button.button == sdl.BUTTON_RIGHT {
			b.pressed = 0
			b.menu.active = false
			_ = menu_open(b, g, event.button.x, event.button.y)
		} else if event.button.button == sdl.BUTTON_LEFT &&
		   row >= 0 &&
		   menu_enabled(b, Menu_Action(row)) {
			b.pressed = clay.ID("menu-item", u32(row)).id
		} else {
			b.pressed = 0
			b.menu.active = false
		}
		return true
	case .MOUSE_BUTTON_UP:
		if event.button.button != sdl.BUTTON_LEFT {return false}
		was := b.pressed
		b.pressed = 0
		row := menu_action_at(b, g, event.button.x, event.button.y)
		if row >= 0 && was == clay.ID("menu-item", u32(row)).id {
			menu_execute(b, Menu_Action(row))
		}
		return true
	case .MOUSE_WHEEL:
		if header_hit(clay.ID("context-menu"), event.wheel.mouse_x, event.wheel.mouse_y) {
			amount := event.wheel.direction == .FLIPPED ? -event.wheel.y : event.wheel.y
			b.menu.first -= int(amount)
			b.menu.selected = -1
			menu_reveal(b, g)
		} else {b.menu.active = false}
		return true
	case .KEY_DOWN:
		switch event.key.key {
		case sdl.K_ESCAPE:
			b.menu.active = false
		case sdl.K_UP, sdl.K_DOWN, sdl.K_HOME, sdl.K_END:
			i := b.menu.selected
			count := MENU_ACTION_COUNT
			direction := event.key.key == sdl.K_UP || event.key.key == sdl.K_END ? -1 : 1
			if event.key.key == sdl.K_HOME {i = -1}
			if event.key.key == sdl.K_END || i < 0 && direction < 0 {i = count}
			for _ in 0 ..< count {
				i = (i + direction + count) % count
				if menu_enabled(b, Menu_Action(i)) {b.menu.selected = i; break}
			}
			menu_reveal(b, g)
		case sdl.K_RETURN:
			if !event.key.repeat &&
			   b.menu.selected >= 0 {menu_execute(b, Menu_Action(b.menu.selected))}
		case:
			b.menu.active = false
			return false
		}
		return true
	}
	return false
}

// Build the soft alpha gradient once per size and scale. One blended texture
// avoids the visible bands produced by overlapping low-alpha rectangles.
// 4x4 Bayer matrix in [-0.5, 0.5) to dither 8-bit shadow quantization on dark backgrounds.
@(rodata)
BAYER_4X4 := [4][4]f32 {
	{-0.46875, 0.03125, -0.34375, 0.15625},
	{0.28125, -0.21875, 0.40625, -0.09375},
	{-0.28125, 0.21875, -0.40625, 0.09375},
	{0.46875, -0.03125, 0.34375, -0.15625},
}

menu_shadow_texture :: proc(p: ^Painter, box: clay.BoundingBox, scale: f32) -> ^sdl.Texture {
	padding, radius, sigma := 21 * scale, 8 * scale, 7 * scale
	dark := theme == DARK_THEME
	size := [2]i32 {
		i32(math.ceil(box.width + 2 * padding)),
		i32(math.ceil(box.height + 2 * padding)),
	}
	if p.menu_shadow != nil &&
	   p.menu_shadow_size == size &&
	   p.menu_shadow_scale == scale &&
	   p.menu_shadow_dark == dark {return p.menu_shadow}
	surface := sdl.CreateSurface(size[0], size[1], .RGBA32)
	assert(surface != nil, string(sdl.GetError()))
	defer sdl.DestroySurface(surface)
	pixels := cast([^]u8)surface.pixels
	peak := dark ? f32(115) : f32(32)
	dither_amp := dark ? f32(12) : f32(1)
	inv_sigma := 1.0 / (sigma * math.sqrt(f32(2)))
	half_w, half_h := box.width / 2, box.height / 2
	cx, cy := padding + half_w, padding + half_h
	for y in 0 ..< int(size[1]) {
		qy := abs(f32(y) + 0.5 - cy) - half_h + radius
		outside_y := max(qy, 0)
		row := pixels[y * int(surface.pitch):]
		bayer_row := BAYER_4X4[y & 3]
		for x in 0 ..< int(size[0]) {
			qx := abs(f32(x) + 0.5 - cx) - half_w + radius
			outside_x := max(qx, 0)
			distance :=
				math.sqrt(outside_x * outside_x + outside_y * outside_y) +
				min(max(qx, qy), 0) -
				radius
			alpha := peak * math.erfc(distance * inv_sigma)
			if alpha > 0.5 {alpha = clamp(alpha + bayer_row[x & 3] * dither_amp, 0, 255)}
			row[x * 4 + 3] = u8(math.round(alpha))
		}
	}
	texture := sdl.CreateTextureFromSurface(p.renderer, surface)
	assert(texture != nil, string(sdl.GetError()))
	sdl_check(sdl.SetTextureBlendMode(texture, sdl.BLENDMODE_BLEND))
	if p.menu_shadow != nil {sdl.DestroyTexture(p.menu_shadow)}
	p.menu_shadow, p.menu_shadow_size, p.menu_shadow_scale, p.menu_shadow_dark =
		texture, size, scale, dark
	return texture
}

popup_shadow_layout :: proc(box: clay.BoundingBox, scale: f32, p: ^Painter) {
	padding := 21 * scale
	shadow := menu_shadow_texture(p, box, scale)
	if clay.UI()(
	{
		layout = {
			sizing = {
				clay.SizingFixed(f32(p.menu_shadow_size[0])),
				clay.SizingFixed(f32(p.menu_shadow_size[1])),
			},
		},
		floating = {
			attachTo = .Root,
			offset = {box.x - padding, box.y + 4 * scale - padding},
			zIndex = 4,
			pointerCaptureMode = .Passthrough,
		},
		image = {imageData = shadow},
	},
	) {}
}

@(rodata)
MENU_ACTION_NAMES := [Menu_Action]string {
	.Cut         = "cut",
	.Copy        = "copy",
	.Copy_Path   = "copy path",
	.Paste       = "paste",
	.Rename      = "rename",
	.New_Folder  = "new folder",
	.Terminal    = "open terminal",
	.Trash       = "move to trash",
	.Delete      = "delete permanently",
	.Restore     = "restore",
	.Empty_Trash = "empty trash",
	.Open_With   = "open with…",
	.Compress    = "compress…",
	.Extract     = "extract",
}

@(rodata)
MENU_ACTION_ICONS := [Menu_Action]Icon {
	.Cut         = .Cut,
	.Copy        = .CopyPath,
	.Copy_Path   = .Link,
	.Paste       = .Paste,
	.Rename      = .Rename,
	.New_Folder  = .NewFolder,
	.Terminal    = .OpenTerminal,
	.Trash       = .Trash,
	.Delete      = .Trash,
	.Restore     = .Restore,
	.Empty_Trash = .Trash,
	.Open_With   = .OpenWith,
	.Compress    = .Archive,
	.Extract     = .Archive,
}

menu_layout :: proc(b: ^Browser, g: Geometry, p: ^Painter) {
	// Keep measured geometry available for input before the popup's first frame.
	max_width: f32 = 0
	for name, action in MENU_ACTION_NAMES {
		if !menu_visible(b, action) {continue}
		max_width = max(max_width, f32(text_width(p.font, name)))
	}
	if max_width == 0 {max_width = f32(text_width(p.font, MENU_ACTION_NAMES[.Trash]))}
	b.menu.width = max_width + 60 * g.scale
	if !b.menu.active {return}
	menu_reveal(b, g)
	box := menu_box(b, g)
	popup_shadow_layout(box, g.scale, p)
	if clay.UI(clay.ID("context-menu"))(
	{
		layout = {
			sizing = {clay.SizingFixed(box.width), clay.SizingFixed(box.height)},
			padding = clay.PaddingAll(1),
		},
		floating = {attachTo = .Root, offset = {box.x, box.y}, zIndex = 5},
		backgroundColor = theme.border,
		cornerRadius = clay.CornerRadiusAll(8 * g.scale + 1),
	},
	) {
		if clay.UI()(
		{
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingGrow()},
				padding = clay.PaddingAll(u16(4 * g.scale)),
				layoutDirection = .TopToBottom,
			},
			backgroundColor = theme.panel,
			cornerRadius = clay.CornerRadiusAll(8 * g.scale),
		},
		) {
			rows := menu_rows(b, g)
			row, prev_group := -1, -1
			for name, action in MENU_ACTION_NAMES {
				if !menu_visible(b, action) {continue}
				row += 1
				if row < b.menu.first || row >= b.menu.first + rows {continue}
				group := MENU_ACTION_GROUPS[action]
				if prev_group >= 0 && group != prev_group {
					if clay.UI()(
					{
						layout = {
							sizing = {
								clay.SizingGrow(),
								clay.SizingFixed(menu_separator_height(g.scale)),
							},
							padding = {
								left = u16(8 * g.scale),
								right = u16(8 * g.scale),
								top = u16(4 * g.scale),
								bottom = u16(4 * g.scale),
							},
						},
					},
					) {
						if clay.UI()(
						{
							layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(1)}},
							backgroundColor = theme.border,
						},
						) {}
					}
				}
				prev_group = group
				id := clay.ID("menu-item", u32(action))
				enabled := menu_enabled(b, action)
				background: clay.Color
				if enabled {
					if b.pressed == id.id && b.hovered == id.id {
						background = theme.pressed
					} else if (b.pressed == 0 && b.hovered == id.id) ||
					   b.menu.selected == int(action) {
						background = theme.hover
					}
				}
				if clay.UI(id)(
				{
					layout = {
						sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)},
						padding = {left = u16(12 * g.scale), right = u16(12 * g.scale)},
						childGap = u16(10 * g.scale),
						childAlignment = {y = .Center},
					},
					backgroundColor = background,
					cornerRadius = clay.CornerRadiusAll(4 * g.scale),
				},
				) {
					icon_element(p, MENU_ACTION_ICONS[action], g.scale)
					text_color :=
						!enabled ? theme.muted : (action == .Delete ? theme.destructive_hover : theme.text)
					label(name, text_color, g.font_size)
				}
			}
		}
	}
}
