package main

import clay "../vendor/clay"
import "core:c"
import "core:container/lru"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import sdl "vendor:sdl3"
import image "vendor:sdl3/image"
import ttf "vendor:sdl3/ttf"

Icon :: enum {
	File,
	Folder,
	Symlink,
	Document,
	Code,
	Image,
	Audio,
	Video,
	Archive,
	Spreadsheet,
	Font,
	Terminal,
	Database,
	PlaceHome,
	PlaceDesktop,
	PlaceDownloads,
	PlacePictures,
	PlaceMusic,
	PlaceVideos,
	PlaceFilesystem,
	Unmount,
	Cut,
	CopyPath,
	Link,
	Paste,
	Rename,
	NewFolder,
	Restore,
	OpenWith,
	OpenTerminal,
	Trash,
	Check,
	Close,
	ChevronRight,
	SortAscending,
	SortDescending,
	Move,
	MoveHorizontal,
	MoveVertical,
	ListView,
	IconView,
}

ICON_SOURCES :: [Icon]string {
	.File            = #load("../vendor/lucide/file.svg"),
	.Folder          = #load("../vendor/lucide/folder.svg"),
	.Symlink         = #load("../vendor/lucide/file-symlink.svg"),
	.Document        = #load("../vendor/lucide/file-text.svg"),
	.Code            = #load("../vendor/lucide/file-code.svg"),
	.Image           = #load("../vendor/lucide/file-image.svg"),
	.Audio           = #load("../vendor/lucide/file-music.svg"),
	.Video           = #load("../vendor/lucide/file-video-camera.svg"),
	.Archive         = #load("../vendor/lucide/file-archive.svg"),
	.Spreadsheet     = #load("../vendor/lucide/file-spreadsheet.svg"),
	.Font            = #load("../vendor/lucide/file-type.svg"),
	.Terminal        = #load("../vendor/lucide/file-terminal.svg"),
	.Database        = #load("../vendor/lucide/file-database.svg"),
	.PlaceHome       = #load("../vendor/lucide/house.svg"),
	.PlaceDesktop    = #load("../vendor/lucide/monitor.svg"),
	.PlaceDownloads  = #load("../vendor/lucide/folder-down.svg"),
	.PlacePictures   = #load("../vendor/lucide/image.svg"),
	.PlaceMusic      = #load("../vendor/lucide/eighth-notes.svg"),
	.PlaceVideos     = #load("../vendor/lucide/film.svg"),
	.PlaceFilesystem = #load("../vendor/lucide/hard-drive.svg"),
	.Unmount         = #load("../vendor/lucide/eject.svg"),
	.Cut             = #load("../vendor/lucide/scissors.svg"),
	.CopyPath        = #load("../vendor/lucide/copy.svg"),
	.Link            = #load("../vendor/lucide/link.svg"),
	.Paste           = #load("../vendor/lucide/clipboard-paste.svg"),
	.Rename          = #load("../vendor/lucide/pencil.svg"),
	.NewFolder       = #load("../vendor/lucide/folder-plus.svg"),
	.Restore         = #load("../vendor/lucide/undo-2.svg"),
	.OpenWith        = #load("../vendor/lucide/app-window.svg"),
	.OpenTerminal    = #load("../vendor/lucide/terminal.svg"),
	.Trash           = #load("../vendor/lucide/trash.svg"),
	.Check           = #load("../vendor/lucide/check.svg"),
	.Close           = #load("../vendor/lucide/x.svg"),
	.ChevronRight    = #load("../vendor/lucide/chevron-right.svg"),
	.SortAscending   = #load("../vendor/lucide/chevron-down.svg"),
	.SortDescending  = #load("../vendor/lucide/chevron-up.svg"),
	.Move            = #load("../vendor/lucide/move.svg"),
	.MoveHorizontal  = #load("../vendor/lucide/move-horizontal.svg"),
	.MoveVertical    = #load("../vendor/lucide/move-vertical.svg"),
	.ListView        = #load("../vendor/lucide/list.svg"),
	.IconView        = #load("../vendor/lucide/layout-grid.svg"),
}

entry_icon :: proc(entry: os.File_Info) -> Icon {
	if entry.type == .Directory {return .Folder}
	if entry.type == .Symlink {return .Symlink}
	if entry.type != .Regular {return .File}
	name := strings.to_lower(entry.name, context.temp_allocator)
	switch name {
	case "justfile",
	     "makefile",
	     "gnumakefile",
	     "dockerfile",
	     "containerfile",
	     ".gitignore",
	     ".gitattributes":
		return .Code
	case "readme", "license", "copying", "changelog":
		return .Document
	case ".bashrc", ".zshrc", ".profile":
		return .Terminal
	}
	ext := os.ext(name)
	switch ext {
	case ".txt",
	     ".md",
	     ".markdown",
	     ".rst",
	     ".adoc",
	     ".log",
	     ".pdf",
	     ".doc",
	     ".docx",
	     ".odt",
	     ".rtf",
	     ".tex":
		return .Document
	case ".odin",
	     ".c",
	     ".h",
	     ".cc",
	     ".cpp",
	     ".hpp",
	     ".rs",
	     ".go",
	     ".py",
	     ".js",
	     ".jsx",
	     ".ts",
	     ".tsx",
	     ".html",
	     ".css",
	     ".scss",
	     ".java",
	     ".kt",
	     ".lua",
	     ".rb",
	     ".php",
	     ".swift",
	     ".zig",
	     ".json",
	     ".jsonc",
	     ".toml",
	     ".yaml",
	     ".yml",
	     ".xml",
	     ".ini",
	     ".conf",
	     ".nix",
	     ".desktop",
	     ".service":
		return .Code
	case ".png",
	     ".jpg",
	     ".jpeg",
	     ".gif",
	     ".webp",
	     ".avif",
	     ".heic",
	     ".bmp",
	     ".tif",
	     ".tiff",
	     ".svg",
	     ".ico",
	     ".jxl":
		return .Image
	case ".mp3", ".flac", ".wav", ".ogg", ".opus", ".m4a", ".aac", ".aiff":
		return .Audio
	case ".mp4", ".mkv", ".webm", ".mov", ".avi", ".m4v", ".mpeg", ".mpg":
		return .Video
	case ".zip",
	     ".tar",
	     ".gz",
	     ".bz2",
	     ".xz",
	     ".zst",
	     ".7z",
	     ".rar",
	     ".tgz",
	     ".txz",
	     ".deb",
	     ".rpm",
	     ".iso":
		return .Archive
	case ".csv", ".tsv", ".xls", ".xlsx", ".ods":
		return .Spreadsheet
	case ".ttf", ".otf", ".woff", ".woff2":
		return .Font
	case ".sh", ".bash", ".zsh", ".fish", ".bat", ".cmd", ".ps1", ".exe", ".appimage":
		return .Terminal
	case ".db", ".sqlite", ".sqlite3":
		return .Database
	}
	return .File
}

TEXT_CACHE_LIMIT :: 512

Painter :: struct {
	renderer:          ^sdl.Renderer,
	engine:            ^ttf.TextEngine,
	font:              ^ttf.Font,
	text_generation:   u32,
	texts:             lru.Cache(string, ^ttf.Text),
	evicted:           [dynamic]^ttf.Text,
	icons:             [Icon]^sdl.Texture,
	large_icons:       [Icon]^sdl.Texture,
	large_icon_scale:  f32,
	menu_shadow:       ^sdl.Texture,
	menu_shadow_size:  [2]i32,
	menu_shadow_scale: f32,
	menu_shadow_dark:  bool,
}

// The returned path is owned. No font data is copied into the executable.
system_monospace_path :: proc() -> string {
	state, output, errors, err := os.process_exec(
		{command = {"fc-match", "--format=%{file}", "monospace"}},
		context.allocator,
	)
	defer delete(errors)
	if err != nil || state.exit_code != 0 || len(output) == 0 {
		fmt.eprintln("cannot find the system monospace font; check fontconfig and fc-match")
		delete(output)
		return ""
	}
	return string(output)
}

sdl_check :: proc(ok: bool) {
	if !ok {panic(string(sdl.GetError()))}
}

window_icon :: proc(window: ^sdl.Window) {
	svg :: #load("../assets/stuff.svg")
	stream := sdl.IOFromConstMem(raw_data(svg), uint(len(svg)))
	assert(stream != nil, string(sdl.GetError()))
	defer sdl.CloseIO(stream)
	surface := image.LoadSizedSVG_IO(stream, 256, 256)
	assert(surface != nil, string(sdl.GetError()))
	defer sdl.DestroySurface(surface)
	// Compositors without the icon protocol use the matching desktop entry.
	_ = sdl.SetWindowIcon(window, surface)
}

icon_surface :: proc(kind: Icon, size: i32) -> ^sdl.Surface {
	sources := ICON_SOURCES
	svg, _ := strings.replace_all(sources[kind], "currentColor", "#ffffff", context.temp_allocator)
	stream := sdl.IOFromConstMem(raw_data(svg), uint(len(svg)))
	if stream == nil {return nil}
	defer sdl.CloseIO(stream)
	return image.LoadSizedSVG_IO(stream, size, size)
}

icon_color :: proc(kind: Icon) -> clay.Color {
	if kind == .Move || kind == .MoveHorizontal || kind == .MoveVertical {return theme.background}
	return theme.muted
}

painter_load_icon :: proc(p: ^Painter, kind: Icon, size: i32, slot: ^^sdl.Texture) {
	if slot^ != nil {sdl.DestroyTexture(slot^)}
	surface := icon_surface(kind, size)
	assert(surface != nil, string(sdl.GetError()))
	defer sdl.DestroySurface(surface)
	texture := sdl.CreateTextureFromSurface(p.renderer, surface)
	assert(texture != nil, string(sdl.GetError()))
	color := icon_color(kind)
	sdl_check(sdl.SetTextureColorMod(texture, u8(color[0]), u8(color[1]), u8(color[2])))
	slot^ = texture
}

painter_load_icons :: proc(p: ^Painter, scale: f32) {
	for _, kind in ICON_SOURCES {
		painter_load_icon(p, kind, i32(icon_size(kind) * scale), &p.icons[kind])
	}
}

painter_load_large_icons :: proc(p: ^Painter, scale: f32) {
	if p.large_icon_scale == scale {return}
	for kind in Icon {
		if kind > .Database {break}
		painter_load_icon(p, kind, i32(48 * scale), &p.large_icons[kind])
	}
	p.large_icon_scale = scale
}

painter_destroy :: proc(p: ^Painter) {
	if p.menu_shadow != nil {sdl.DestroyTexture(p.menu_shadow)}
	for icon in p.icons {
		if icon != nil {sdl.DestroyTexture(icon)}
	}
	for texture in p.large_icons {if texture != nil {sdl.DestroyTexture(texture)}}
	lru.destroy(&p.texts, true)
	painter_flush_evicted(p)
	delete(p.evicted)
	text_widths_destroy()
}

painter_text_evict :: proc(key: string, value: ^ttf.Text, user_data: rawptr) {
	delete(key)
	append(&(cast(^Painter)user_data).evicted, value)
}

painter_flush_evicted :: proc(p: ^Painter) {
	for text in p.evicted {ttf.DestroyText(text)}
	clear(&p.evicted)
}

// Shaping dominates label fitting, and rows repeat the same labels every frame.
// The cache follows one font; a size change bumps its generation.
Text_Widths :: struct {
	font:       ^ttf.Font,
	generation: u32,
	widths:     map[string]i32, // Owned keys.
}
text_widths: Text_Widths

text_widths_clear :: proc() {
	for key in text_widths.widths {delete(key)}
	clear(&text_widths.widths)
}

text_widths_destroy :: proc() {
	text_widths_clear()
	delete(text_widths.widths)
	text_widths = {}
}

text_width :: proc(font: ^ttf.Font, value: string) -> i32 {
	if value == "" {return 0}
	generation := ttf.GetFontGeneration(font)
	if text_widths.font != font || text_widths.generation != generation {
		text_widths_clear()
		text_widths.font, text_widths.generation = font, generation
	}
	if width, ok := text_widths.widths[value]; ok {return width}
	width, height: c.int
	sdl_check(ttf.GetStringSize(font, raw_data(value), uint(len(value)), &width, &height))
	if len(text_widths.widths) >= 8192 {text_widths_clear()}
	text_widths.widths[strings.clone(value)] = width
	return width
}

// Grapheme start offsets plus the end of the value. Temporary or caller-owned.
label_boundaries :: proc(value: string, allocator := context.temp_allocator) -> [dynamic]int {
	boundaries := make([dynamic]int, allocator)
	append(&boundaries, 0)
	clusters := utf8.decode_grapheme_iterator_make(value)
	for _, cluster in utf8.decode_grapheme_iterate(&clusters) {
		append(&boundaries, cluster.byte_index + len(cluster.text))
	}
	return boundaries
}

// Keep the whole extension when it fits, even if that needs a longer suffix.
label_minimum_suffix :: proc(
	font: ^ttf.Font,
	value: string,
	boundaries: []int,
	width: i32,
	ellipsis: string,
) -> int {
	extension := os.ext(value)
	if extension == "" ||
	   text_width(font, fmt.tprintf("%s%s", ellipsis, extension)) > width {return 0}
	for boundary, i in boundaries {
		if boundary == len(value) - len(extension) {return len(boundaries) - 1 - i}
	}
	return 0
}

// The longest temporary candidate with an ellipsis at its center that fits one
// line, or two lines when lines is set. Returns "" when no candidate fits.
label_center_fit :: proc(
	font: ^ttf.Font,
	value: string,
	width: i32,
	ellipsis: string,
	lines: bool,
) -> (
	result: string,
) {
	boundaries := label_boundaries(value)
	minimum_suffix := label_minimum_suffix(font, value, boundaries[:], width, ellipsis)
	low, high := 0, len(boundaries) - 2
	for low <= high {
		kept := low + (high - low) / 2
		candidate := label_center(value, boundaries[:], kept, minimum_suffix, ellipsis)
		fits: bool
		if lines {
			_, _, fits = split_label_lines(font, candidate, width)
		} else {
			fits = text_width(font, candidate) <= width
		}
		if fits {result, low = candidate, kept + 1} else {high = kept - 1}
	}
	return
}

label_center :: proc(
	value: string,
	boundaries: []int,
	kept, minimum_suffix: int,
	ellipsis: string,
) -> string {
	count := len(boundaries) - 1
	suffix := max(kept / 2, min(kept, minimum_suffix))
	prefix := kept - suffix
	return fmt.tprintf(
		"%s%s%s",
		value[:boundaries[prefix]],
		ellipsis,
		value[boundaries[count - suffix]:],
	)
}

// Split at a grapheme boundary. Prefer balanced lines and keep the final
// extension whole so wrapping never strands a single extension character.
split_label_lines :: proc(
	font: ^ttf.Font,
	value: string,
	width: i32,
) -> (
	first, second: string,
	ok: bool,
) {
	if value == "" {return}
	boundaries := label_boundaries(value)
	count := len(boundaries) - 1
	extension := os.ext(value)
	extension_start := len(value) - len(extension)
	best, best_score := 0, i32(-1)
	for i in 1 ..< count {
		prefix_width := text_width(font, value[:boundaries[i]])
		if prefix_width > width {break}
		suffix_width := text_width(font, value[boundaries[i]:])
		if suffix_width > width {continue}
		score := min(prefix_width, suffix_width)
		if extension_start > 0 && boundaries[i] > extension_start {score -= 2 * width}
		if score > best_score {best, best_score = i, score}
	}
	if best == 0 {return}
	return value[:boundaries[best]], value[boundaries[best]:], true
}

// Returns the input, a static ellipsis, or a temporary string. No ownership transfers.
fit_label :: proc(font: ^ttf.Font, value: string, max_width: f32, middle := false) -> string {
	width := i32(math.floor(max_width))
	if width <= 0 || value == "" {return ""}
	if text_width(font, value) <= width {return value}
	ellipsis :: "…"
	ellipsis_width := text_width(font, ellipsis)
	if width < ellipsis_width {return ""}
	if width == ellipsis_width {return ellipsis}
	if middle {
		fitted := label_center_fit(font, value, width, ellipsis, lines = false)
		return fitted == "" ? ellipsis : fitted
	}
	measured_width: c.int
	measured_length: c.size_t
	sdl_check(
		ttf.MeasureString(
			font,
			raw_data(value),
			uint(len(value)),
			width - ellipsis_width,
			&measured_width,
			&measured_length,
		),
	)
	end := 0
	it := utf8.decode_grapheme_iterator_make(value)
	for _, cluster in utf8.decode_grapheme_iterate(&it) {
		boundary := cluster.byte_index + len(cluster.text)
		if boundary > int(measured_length) {break}
		end = boundary
	}
	if end == 0 {return ellipsis}
	return fmt.tprintf("%s%s", value[:end], ellipsis)
}

Label_Lines :: struct {
	first, second: string,
	count:         int,
}

// Fit a name into at most two lines. Center truncation keeps the start and the
// extension. Returned strings are static or temporary.
fit_label_lines :: proc(font: ^ttf.Font, value: string, max_width: f32) -> Label_Lines {
	width := i32(math.floor(max_width))
	if width <= 0 || value == "" {return {}}
	if text_width(font, value) <= width {return {value, "", 1}}
	if first, second, ok := split_label_lines(font, value, width); ok {return {first, second, 2}}
	ellipsis :: "…"
	ellipsis_width := text_width(font, ellipsis)
	if width < ellipsis_width {return {}}
	if width == ellipsis_width {return {ellipsis, "", 1}}
	fitted := label_center_fit(font, value, width, ellipsis, lines = true)
	if first, second, ok := split_label_lines(font, fitted, width); ok {return {first, second, 2}}
	return {ellipsis, "", 1}
}

measure_text :: proc "c" (
	text: clay.StringSlice,
	config: ^clay.TextElementConfig,
	data: rawptr,
) -> clay.Dimensions {
	w, h: c.int
	if !ttf.GetStringSize(cast(^ttf.Font)data, text.chars, uint(text.length), &w, &h) {
		return {}
	}
	return {f32(w), f32(h)}
}

paint_rounded_rectangle :: proc(
	renderer: ^sdl.Renderer,
	box: clay.BoundingBox,
	data: clay.RectangleRenderData,
) {
	if box.width <= 0 || box.height <= 0 {return}
	limit := min(box.width, box.height) / 2
	r := data.cornerRadius
	radii := [4]f32 {
		clamp(r.topLeft, 0, limit),
		clamp(r.topRight, 0, limit),
		clamp(r.bottomRight, 0, limit),
		clamp(r.bottomLeft, 0, limit),
	}
	centers := [4]sdl.FPoint {
		{box.x + radii[0], box.y + radii[0]},
		{box.x + box.width - radii[1], box.y + radii[1]},
		{box.x + box.width - radii[2], box.y + box.height - radii[2]},
		{box.x + radii[3], box.y + box.height - radii[3]},
	}
	// Unit quarter-circle points, reused for each corner without trigonometry.
	arc :: [9]sdl.FPoint {
		{1, 0},
		{0.98078528, 0.19509032},
		{0.92387953, 0.38268343},
		{0.83146961, 0.55557023},
		{0.70710678, 0.70710678},
		{0.55557023, 0.83146961},
		{0.38268343, 0.92387953},
		{0.19509032, 0.98078528},
		{0, 1},
	}
	color := data.backgroundColor
	tint := sdl.FColor{color[0] / 255, color[1] / 255, color[2] / 255, color[3] / 255}
	// A one-pixel alpha fringe smooths every rounded edge, including unequal corners.
	POINTS :: 4 * len(arc)
	vertices: [1 + 2 * POINTS]sdl.Vertex = ---
	indices: [9 * POINTS]i32 = ---
	vertices[0] = {
		position = {box.x + box.width / 2, box.y + box.height / 2},
		color    = tint,
	}
	for center, corner in centers {
		for point, step in arc {
			index := 1 + corner * len(arc) + step
			direction: sdl.FPoint
			switch corner {
			case 0:
				direction = {-point.x, -point.y}
			case 1:
				direction = {point.y, -point.x}
			case 2:
				direction = point
			case 3:
				direction = {-point.y, point.x}
			}
			radius := max(0, radii[corner] - 0.5)
			vertices[index] = {
				position = {center.x + direction.x * radius, center.y + direction.y * radius},
				color    = tint,
			}
			outer := radii[corner] + 0.5
			vertices[index + POINTS] = {
				position = {center.x + direction.x * outer, center.y + direction.y * outer},
				color    = {tint.r, tint.g, tint.b, 0},
			}
		}
	}
	for i in 0 ..< POINTS {
		a, b := i32(i + 1), i32((i + 1) % POINTS + 1)
		triangles := [9]i32{0, a, b, a, a + POINTS, b + POINTS, a, b + POINTS, b}
		copy(indices[i * 9:][:9], triangles[:])
	}
	// Geometry blends by its vertex colors; paint already set BLENDMODE_BLEND.
	sdl_check(
		sdl.RenderGeometry(
			renderer,
			nil,
			raw_data(vertices[:]),
			len(vertices),
			raw_data(indices[:]),
			len(indices),
		),
	)
}

paint :: proc(p: ^Painter, commands: clay.ClayArray(clay.RenderCommand), width, height: i32) {
	sdl_check(sdl.SetRenderDrawBlendMode(p.renderer, sdl.BLENDMODE_BLEND))
	sdl_check(
		sdl.SetRenderDrawColor(
			p.renderer,
			u8(theme.background[0]),
			u8(theme.background[1]),
			u8(theme.background[2]),
			255,
		),
	)
	sdl_check(sdl.RenderClear(p.renderer))
	if p.texts.capacity == 0 {
		lru.init(&p.texts, TEXT_CACHE_LIMIT)
		p.texts.on_remove = painter_text_evict
		p.texts.on_remove_user_data = p
	}
	generation := ttf.GetFontGeneration(p.font)
	if p.text_generation != generation {
		lru.clear(&p.texts, true)
		painter_flush_evicted(p)
		p.text_generation = generation
	}
	clips := make([dynamic]sdl.Rect, context.temp_allocator)
	for i in 0 ..< commands.length {
		cmd := commands.internalArray[i]
		b := cmd.boundingBox
		#partial switch cmd.commandType {
		case .Rectangle:
			data := cmd.renderData.rectangle
			radius := data.cornerRadius
			if radius.topLeft > 0 ||
			   radius.topRight > 0 ||
			   radius.bottomLeft > 0 ||
			   radius.bottomRight > 0 {
				paint_rounded_rectangle(p.renderer, b, data)
				continue
			}
			color := data.backgroundColor
			sdl_check(
				sdl.SetRenderDrawColor(
					p.renderer,
					u8(color[0]),
					u8(color[1]),
					u8(color[2]),
					u8(color[3]),
				),
			)
			r := sdl.FRect{b.x, b.y, b.width, b.height}
			sdl_check(sdl.RenderFillRect(p.renderer, &r))
		case .Image:
			r := sdl.FRect{math.round(b.x), math.round(b.y), b.width, b.height}
			texture := cast(^sdl.Texture)cmd.renderData.image.imageData
			if cmd.userData != nil {
				angle := cast(^f64)cmd.userData
				sdl_check(
					sdl.RenderTextureRotated(p.renderer, texture, nil, &r, angle^, nil, .NONE),
				)
			} else {sdl_check(sdl.RenderTexture(p.renderer, texture, nil, &r))}
		case .Text:
			data := cmd.renderData.text
			value := string(data.stringContents.chars[:data.stringContents.length])
			if value == "" {continue}
			text, ok := lru.get(&p.texts, value)
			if !ok {
				text = ttf.CreateText(p.engine, p.font, raw_data(value), uint(len(value)))
				assert(text != nil, string(sdl.GetError()))
				lru.set(&p.texts, strings.clone(value), text)
			}
			color := data.textColor
			sdl_check(
				ttf.SetTextColor(text, u8(color[0]), u8(color[1]), u8(color[2]), u8(color[3])),
			)
			sdl_check(ttf.DrawRendererText(text, math.round(b.x), math.round(b.y)))
		case .ScissorStart:
			parent := sdl.Rect{0, 0, width, height}
			if len(clips) > 0 {parent = clips[len(clips) - 1]}
			left, top := parent.x, parent.y
			right, bottom := parent.x + parent.w, parent.y + parent.h
			// Floating clip roots emit .ScissorStart without per-axis flags; clip both axes.
			both := !cmd.renderData.clip.horizontal && !cmd.renderData.clip.vertical
			if cmd.renderData.clip.horizontal || both {
				left = max(left, i32(math.floor(b.x)))
				right = min(right, i32(math.ceil(b.x + b.width)))
			}
			if cmd.renderData.clip.vertical || both {
				top = max(top, i32(math.floor(b.y)))
				bottom = min(bottom, i32(math.ceil(b.y + b.height)))
			}
			r := sdl.Rect{left, top, max(0, right - left), max(0, bottom - top)}
			append(&clips, r)
			sdl_check(sdl.SetRenderClipRect(p.renderer, &r))
		case .ScissorEnd:
			assert(len(clips) > 0)
			pop(&clips)
			if len(clips) == 0 {
				sdl_check(sdl.SetRenderClipRect(p.renderer, nil))
			} else {
				sdl_check(sdl.SetRenderClipRect(p.renderer, &clips[len(clips) - 1]))
			}
		case:
			panic("unsupported Clay render command")
		}
	}
	assert(len(clips) == 0)
	sdl_check(sdl.RenderPresent(p.renderer))
	painter_flush_evicted(p)
}
