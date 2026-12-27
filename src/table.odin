package main

import clay "../vendor/clay"
import "core:fmt"
import "core:math"
import "core:time"
import sdl "vendor:sdl3"

SIDEBAR_WIDTH :: 192
THUMBNAIL_LOGICAL :: 96
// Thumbnails are cached at this physical pixel size.
THUMBNAIL_PIXELS :: 256
MIN_WINDOW_WIDTH :: SIDEBAR_WIDTH + 592
MIN_WINDOW_HEIGHT :: 240

box_contains :: proc(box: clay.BoundingBox, x, y: f32) -> bool {
	return x >= box.x && y >= box.y && x < box.x + box.width && y < box.y + box.height
}

Geometry :: struct {
	width, height, scale, tabs, header, footer, row, list_top: f32,
	padding, gap, sidebar, list_padding, font_size:            f32,
	columns:                                                   [Column]f32,
	row_gap, transfers, table_width, horizontal_bar:           f32,
	rows, stride:                                              int,
	grid:                                                      bool,
	cell_height, cell_width:                                   f32,
}

geometry :: proc(
	width, height: i32,
	scale: f32,
	font_size: f32 = 14,
	font_height: f32 = 0,
	tab_count: int = 1,
	icons := false,
) -> Geometry {
	g := Geometry {
		width        = f32(width),
		height       = f32(height),
		scale        = scale,
		header       = max(36, font_height + 12) * scale,
		footer       = max(40, font_height + 12) * scale,
		row          = max(30, font_height + 8) * scale,
		row_gap      = 2 * f32(u16(1.5 * scale)),
		font_size    = font_size * scale,
		padding      = 16 * scale,
		gap          = 24 * scale,
		sidebar      = SIDEBAR_WIDTH * scale,
		list_padding = 4 * scale,
	}
	if tab_count > 1 {g.tabs = g.row + 2 * g.row_gap}
	g.header += g.tabs
	g.list_top = g.header + (icons ? 0 : g.row) + g.list_padding
	g.columns[.Size] = 112 * scale
	g.columns[.Type] = 88 * scale
	g.columns[.Modified] = 184 * scale
	name_width := g.width - g.sidebar - 2 * g.padding
	for width, column in g.columns {
		if column != .Name {name_width -= width + g.gap}
	}
	g.columns[.Name] = max(200 * scale, name_width)
	g.table_width = g.width - g.sidebar + (g.columns[.Name] - name_width)
	if table_scroll_max(g) > 0 {g.horizontal_bar = 12 * scale}
	g.stride = 1
	if icons {
		g.grid = true
		g.horizontal_bar = 0
		g.table_width = g.width - g.sidebar
		available := max(1, g.width - g.sidebar - 2 * g.padding - 12 * scale)
		g.stride = max(1, int(available / ((THUMBNAIL_LOGICAL + 48) * scale)))
		g.cell_width = available / f32(g.stride)
		// Reserve two filename lines below the thumbnail.
		g.cell_height = max(132, THUMBNAIL_LOGICAL + 20 + 2 * font_height) * scale
	}
	item_height := g.grid ? g.cell_height : g.row
	g.rows = max(1, int((list_bottom(g) - g.list_top) / item_height)) * g.stride
	return g
}

list_layout :: proc(g: Geometry) -> clay.LayoutConfig {
	return {
		sizing = {clay.SizingGrow(), clay.SizingGrow()},
		padding = {top = u16(g.list_padding), bottom = u16(g.list_padding + g.horizontal_bar)},
		layoutDirection = .TopToBottom,
	}
}

table_scroll_max :: proc(g: Geometry) -> f32 {
	return max(0, g.table_width - (g.width - g.sidebar))
}

table_scroll_offset :: proc(b: ^Browser, g: Geometry) -> f32 {
	return clamp(b.scroll_x * g.scale, 0, table_scroll_max(g))
}

table_scroll_by :: proc(b: ^Browser, g: Geometry, pixels: f32) -> bool {
	previous := b.scroll_x
	b.scroll_x = clamp(b.scroll_x + pixels / g.scale, 0, table_scroll_max(g) / g.scale)
	return b.scroll_x != previous
}

column_at :: proc(g: Geometry, x: f32, offset: f32 = 0) -> (Column, bool) {
	if g.grid || x < g.sidebar || x >= g.width {return .Name, false}
	left := g.sidebar + g.padding - offset
	for width, column in g.columns {
		if x >= left && x < left + width {return column, true}
		left += width + g.gap
	}
	return .Name, false
}

list_bottom :: proc(g: Geometry) -> f32 {
	return g.height - g.footer - g.list_padding - g.horizontal_bar
}

viewport_config :: proc() -> clay.ElementDeclaration {
	return {
		layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}, layoutDirection = .TopToBottom},
		clip = {horizontal = true, vertical = true},
	}
}

row_at :: proc(g: Geometry, y: f32, first, count: int) -> int {
	if y < g.list_top || y >= list_bottom(g) {return -1}
	index := first + int((y - g.list_top) / g.row)
	return index < count ? index : -1
}

// The extra right inset clears the vertical scrollbar thumb when it is shown.
list_insets :: proc(count, rows: int, scale: f32) -> (left, right: u16) {
	left = u16(6 * scale)
	right = left
	if count > rows {right = u16(7 * scale)}
	return
}

row_layout :: proc(g: Geometry) -> clay.LayoutConfig {
	return {
		sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)},
		padding = {left = u16(g.padding), right = u16(g.padding)},
		childGap = u16(g.gap),
		childAlignment = {y = .Center},
	}
}

column_layout :: proc(g: Geometry, column: Column) -> clay.LayoutConfig {
	align: clay.LayoutAlignmentX = .Left
	if column == .Size {align = .Right}
	return {
		sizing = {clay.SizingFixed(g.columns[column]), clay.SizingGrow()},
		childGap = u16(12 * g.scale),
		childAlignment = {x = align, y = .Center},
	}
}

label :: proc(value: string, color: clay.Color, font_size: f32) {
	clay.Text(value, {textColor = color, fontSize = u16(font_size), wrapMode = .None})
}

icon_size :: proc(kind: Icon) -> f32 {
	#partial switch kind {
	case .Unmount, .Close:
		return 12
	case .SortAscending, .SortDescending:
		return 14
	}
	return 18
}

// A supplied rotation angle must outlive the layout's render commands.
icon_element :: proc(p: ^Painter, kind: Icon, scale: f32, rotation: ^f64 = nil) {
	size := icon_size(kind) * scale
	if clay.UI()(
	{
		layout = {sizing = {clay.SizingFixed(size), clay.SizingFixed(size)}},
		image = {imageData = p.icons[kind]},
		userData = rotation,
	},
	) {}
}

progress_line :: proc(id: clay.ElementId, fraction, scale: f32, width: f32 = -1) {
	sizing := clay.SizingGrow()
	if width >= 0 {sizing = clay.SizingFixed(width)}
	if clay.UI(id)(
	{
		layout = {sizing = {sizing, clay.SizingFixed(2 * scale)}},
		backgroundColor = theme.inactive_selection,
		cornerRadius = clay.CornerRadiusAll(scale),
	},
	) {
		if clay.UI(clay.ID("progress-fill", id.id))(
		{
			layout = {sizing = {clay.SizingPercent(fraction), clay.SizingGrow()}},
			backgroundColor = theme.muted,
			cornerRadius = clay.CornerRadiusAll(scale),
		},
		) {}
	}
}

format_modified :: proc(stamp: time.Time) -> string {
	date: sdl.DateTime
	if !sdl.TimeToDateTime(sdl.Time(time.to_unix_nanoseconds(stamp)), &date, true) {return "—"}
	return fmt.tprintf(
		"%02d.%02d.%04d %02d:%02d",
		date.day,
		date.month,
		date.year,
		date.hour,
		date.minute,
	)
}

table_header :: proc(b: ^Browser, g: Geometry, p: ^Painter) {
	if clay.UI()(
	{
		layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(g.row)}},
		clip = {horizontal = true, childOffset = {-table_scroll_offset(b, g), 0}},
	},
	) {
		header := row_layout(g)
		header.sizing.width = clay.SizingFixed(g.table_width)
		if clay.UI()({layout = header, backgroundColor = theme.panel}) {
			names := [Column]string {
				.Name     = "name",
				.Size     = "size",
				.Type     = "type",
				.Modified = "modified",
			}
			for name, column in names {
				id := clay.ID("column", u32(column))
				col := column_layout(g, column)
				col.childGap = u16(6 * g.scale)
				if clay.UI(id)({layout = col}) {
					if column == .Name {
						// Align the heading with filenames, after the file icon.
						if clay.UI()(
						{layout = {sizing = {width = clay.SizingFixed(24 * g.scale)}}},
						) {}
					}
					color := theme.muted
					if column == b.sort_column || b.hovered == id.id {color = theme.text}
					label(name, color, g.font_size)
					if column == b.sort_column {
						kind: Icon = .SortAscending
						if b.descending {kind = .SortDescending}
						if clay.UI()({layout = {padding = {top = u16(math.round(2 * g.scale))}}}) {
							icon_element(p, kind, g.scale)
						}
					}
				}
			}
		}
	}
}

table_row :: proc(b: ^Browser, index: int, g: Geometry, p: ^Painter) {
	source := b.visible[index]
	entry := b.entries[source]
	color: clay.Color
	if b.marks[source] {
		color = theme.selected
		if b.places.focused {color = theme.inactive_selection}
	}
	color = hover_color(b, clay.ID("row", u32(source)), color)
	inset, right_inset := list_insets(len(b.visible), g.rows, g.scale)
	inner := row_layout(g)
	inner.sizing.height = clay.SizingGrow()
	inner.padding.left -= inset
	inner.padding.right -= right_inset
	if clay.UI(clay.ID("row", u32(source)))(
	{
		layout = {
			sizing = {clay.SizingFixed(g.table_width), clay.SizingFixed(g.row)},
			padding = {
				left = inset,
				right = right_inset,
				top = u16(g.row_gap / 2),
				bottom = u16(g.row_gap / 2),
			},
		},
	},
	) {
		if clay.UI()(
		{
			layout = inner,
			backgroundColor = color,
			cornerRadius = clay.CornerRadiusAll(6 * g.scale),
		},
		) {
			if clay.UI()({layout = column_layout(g, .Name)}) {
				icon_element(p, entry_icon(entry), g.scale)
				label(
					fit_label(p.font, entry.name, g.columns[.Name] - 30 * g.scale, middle = true),
					len(b.cut_paths) > 0 && b.cut_paths[entry.fullpath] ? theme.muted : theme.text,
					g.font_size,
				)
			}
			if clay.UI()({layout = column_layout(g, .Size)}) {
				value := "—"
				if entry.type == .Regular {
					value = format_size(entry.size)
				} else if entry.type == .Directory &&
				   b.size_service != nil &&
				   b.path != TRASH_PATH {
					if cached, ok := b.sizes[entry.fullpath]; ok && cached.state == .Known {
						value = format_size(cached.bytes)
					} else if !ok || cached.state == .Pending {
						value = "…"
					}
				}
				label(fit_label(p.font, value, g.columns[.Size]), theme.muted, g.font_size)
			}
			if clay.UI()({layout = column_layout(g, .Type)}) {
				label(
					fit_label(p.font, entry_type(entry), g.columns[.Type]),
					theme.muted,
					g.font_size,
				)
			}
			if clay.UI()({layout = column_layout(g, .Modified)}) {
				label(
					fit_label(
						p.font,
						format_modified(entry.modification_time),
						g.columns[.Modified],
					),
					theme.muted,
					g.font_size,
				)
			}
		}
	}
}

layout :: proc(b: ^Browser, g: Geometry, p: ^Painter) -> clay.ClayArray(clay.RenderCommand) {
	b.scroll_x = table_scroll_offset(b, g) / g.scale
	b.first = view_first(g, b.first, len(b.visible))
	b.places.first = clamp(
		b.places.first,
		0,
		max(0, len(b.places.entries) - places_geometry(g).rows),
	)
	size_request_visible(b, g.rows)
	clay.SetLayoutDimensions({g.width, g.height})
	clay.BeginLayout()
	if clay.UI(clay.ID("window"))(
	{
		layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}, layoutDirection = .TopToBottom},
		backgroundColor = theme.panel,
	},
	) {
		tabs_layout(b, g, p)
		header_layout(b, g, p)
		if clay.UI()({layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}}}) {
			places_layout(b, places_geometry(g), p)
			if clay.UI()(
			{
				layout = {
					sizing = {clay.SizingGrow(), clay.SizingGrow()},
					layoutDirection = .TopToBottom,
				},
			},
			) {
				if !g.grid {table_header(b, g, p)}
				if clay.UI()(
				{
					layout = list_layout(g),
					backgroundColor = hover_color(b, clay.ID("files-viewport"), theme.background),
					cornerRadius = {topLeft = 10 * g.scale, bottomLeft = 10 * g.scale},
				},
				) {
					viewport := viewport_config()
					viewport.clip.childOffset.x = -table_scroll_offset(b, g)
					if clay.UI(clay.ID("files-viewport"))(viewport) {
						if len(b.visible) == 0 {
							message :=
								b.path == TRASH_PATH ? "trash is empty" : "this folder is empty"
							if b.search != "" {message = "no matching items"}
							if b.path == TRASH_PATH &&
							   b.pending_trash != nil {message = "loading trash…"}
							if clay.UI()({layout = {padding = clay.PaddingAll(u16(g.padding))}}) {
								label(message, theme.muted, g.font_size)
							}
						}
						if g.grid {grid_rows(b, g, p)} else {
							for i in b.first ..< min(b.first + g.rows + 1, len(b.visible)) {table_row(b, i, g, p)}
						}
					}
				}
			}
		}
		scrollbar_layout(b, g, p, false)
		scrollbar_layout(b, g, p, true)
		table_scrollbar_layout(b, g)
		if clay.UI(clay.ID("footer"))(
		{
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(g.footer)},
				padding = {left = u16(g.padding), right = u16(g.padding)},
				childGap = u16(g.gap),
				childAlignment = {y = .Center},
			},
			backgroundColor = theme.panel,
		},
		) {
			summary, color := browser_summary(b), theme.muted
			if b.path == TRASH_PATH && b.pending_trash != nil {summary = "loading trash…"}
			if b.pending_disk != nil {
				verb := b.pending_disk.unmount ? "unmounting" : "mounting"
				summary = fmt.tprintf("%s %s…", verb, b.pending_disk.device)
			}
			if b.status_error != "" {summary, color = b.status_error, theme.text}
			free_space := ""
			width := g.width - 2 * g.padding
			if b.space.valid {
				free_space = fmt.tprintf("%s free", format_size(b.space.available))
				width -= f32(text_width(p.font, free_space)) + g.gap
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {
				label(fit_label(p.font, summary, width), color, g.font_size)
			}
			if free_space != "" {label(free_space, theme.muted, g.font_size)}
		}
	}
	selection_drag_layout(b)
	menu_layout(b, g, p)
	file_dialog_layout(b, g, p)
	return clay.EndLayout(0)
}
