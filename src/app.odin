#+build linux
package main

import clay "../vendor/clay"
import "core:c"
import "core:flags"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"
import ttf "vendor:sdl3/ttf"

run :: proc() -> int {
	Options :: struct {
		path:     string `args:"pos=0" usage:"folder to browse"`,
		smoke:    bool `usage:"draw one frame and exit"`,
		icons:    bool `usage:"show icon view with image previews"`,
		service:  bool `args:"name=dbus-service,hidden"`,
		selected: [dynamic]string `args:"name=select,manifold" usage:"reveal files from one folder; must be the last option"`,
	}
	using options := Options {
		path = ".",
	}
	flags.parse_or_exit(&options, os.args, .Unix)
	defer delete(selected)
	if service && path == "." {
		home, home_err := os.user_home_dir(context.temp_allocator)
		path = home
		if home_err != nil {path = "/"}
	}
	_ = sdl.SetAppMetadata("stuff", nil, "stuff")
	b: Browser
	defer {
		browser_destroy(&b)
		sdl.Quit()
	}
	b.sorts_path = sort_state_path(context.allocator)
	defer delete(b.sorts_path)
	sort_state_load(&b)
	if len(selected) > 0 {
		groups, err := file_manager_groups(selected[:], true)
		defer file_manager_groups_destroy(groups)
		if err != nil ||
		   len(groups) !=
			   1 {fmt.eprintln("--select requires items from one readable folder"); return 1}
		if err = browser_load(&b, groups[0].folder);
		   err == nil {err = file_manager_select(&b, groups[0].paths[:])}
		if err != nil {fmt.eprintfln("cannot select requested items: %v", err); return 1}
	} else if err := browser_load(&b, path); err != nil {
		fmt.eprintfln("cannot read %s: %v", path, err)
		return 1
	}
	if icons {b.icons = true}
	font_path := system_monospace_path()
	defer delete(font_path)
	if font_path == "" {return 1}
	if !sdl.Init({.VIDEO}) {fmt.eprintln(string(sdl.GetError())); return 1}
	places_init(&b.places)
	b.storage = storage_start(b.path)
	if b.storage == nil {fmt.eprintln("cannot start the storage worker")}
	if !smoke {
		b.watch = watch_start()
		if b.watch == nil {
			browser_message(&b, "folder monitoring is unavailable")
		} else {
			watch_sync(&b)
		}
		b.size_service = size_start()
	}
	active := places_active(&b.places, b.path)
	if active >= 0 {b.places.selected = active}
	if !ttf.Init() {fmt.eprintln(string(sdl.GetError())); return 1}
	defer ttf.Quit()
	window: ^sdl.Window
	renderer: ^sdl.Renderer
	if !sdl.CreateWindowAndRenderer(
		"stuff",
		960,
		640,
		{.RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN},
		&window,
		&renderer,
	) {
		fmt.eprintln(string(sdl.GetError()))
		return 1
	}
	defer sdl.DestroyWindow(window)
	defer sdl.DestroyRenderer(renderer)
	window_icon(window)
	hand := sdl.CreateSystemCursor(.POINTER)
	defer if hand != nil {sdl.DestroyCursor(hand)}
	text_cursor := sdl.CreateSystemCursor(.TEXT)
	defer if text_cursor != nil {sdl.DestroyCursor(text_cursor)}
	font_c := strings.clone_to_cstring(font_path, context.temp_allocator)
	font_points := desktop_font_points()
	font := ttf.OpenFont(font_c, font_points)
	if font ==
	   nil {fmt.eprintfln("cannot load font %s: %s", font_path, string(sdl.GetError())); return 1}
	defer ttf.CloseFont(font)
	engine := ttf.CreateRendererTextEngine(renderer)
	if engine == nil {fmt.eprintln(string(sdl.GetError())); return 1}
	defer ttf.DestroyRendererTextEngine(engine)
	painter := Painter {
		renderer = renderer,
		engine   = engine,
		font     = font,
	}
	defer painter_destroy(&painter)
	if !smoke {b.previews = preview_start(cache_root = preview_cache_root(os.get_env("XDG_CACHE_HOME", context.temp_allocator), os.get_env("HOME", context.temp_allocator)))}
	defer {preview_destroy(b.previews); b.previews = nil}

	clay.SetMaxElementCount(4096)
	memory := make([]u8, clay.MinMemorySize())
	defer delete(memory)
	clay.Initialize(
		clay.CreateArenaWithCapacityAndMemory(uint(len(memory)), raw_data(memory)),
		{960, 640},
		{handler = clay_error},
	)
	defer clay.SetCurrentContext(nil)
	clay.SetMeasureTextFunction(measure_text, font)
	b.file_drag = file_drag_init(window)
	defer {file_drag_destroy(b.file_drag); b.file_drag = nil}
	manager: ^File_Manager
	if !smoke &&
	   dbus_threads_init_default() !=
		   0 {manager = file_manager_start(dbus_bus_get_private(0, nil))}
	defer file_manager_destroy(manager)
	if service &&
	   manager ==
		   nil {fmt.eprintln("cannot own org.freedesktop.FileManager1; another provider may be running"); return 1}

	running, dirty := true, true
	shown := false
	last_scale: f32 = 0
	g: Geometry
	password_input := false
	for running {
		dirty = file_manager_poll(manager, &b, window) || dirty
		dirty = file_drag_poll(&b) || dirty
		dirty = watch_poll(&b) || dirty
		dirty = storage_poll(&b) || dirty
		dirty = size_poll(&b) || dirty
		dirty = preview_poll(b.previews, renderer) || dirty
		dirty = autoscroll_update(&b, g, sdl.GetTicks()) || dirty
		dirty = file_open_poll(&b) || dirty
		dirty = header_update(&b.header, sdl.GetTicks()) || dirty
		dirty = path_edit_update(&b, sdl.GetTicks()) || dirty
		dirty = browser_message_update(&b, sdl.GetTicks()) || dirty
		dirty = archive_prompt_update(&b) || dirty
		path_edit_sync_input(&b.header.edit, window, &password_input)
		hidden :=
			shown && !smoke && sdl.GetWindowFlags(window) & {.HIDDEN, .MINIMIZED, .OCCLUDED} != {}
		if dirty && !hidden {
			width, height: c.int
			scale := sdl.GetWindowDisplayScale(window)
			if scale <= 0 {scale = 1}
			if scale != last_scale {
				density := sdl.GetWindowPixelDensity(window)
				sdl_check(density > 0)
				sdl_check(
					sdl.SetWindowMinimumSize(
						window,
						i32(math.ceil(MIN_WINDOW_WIDTH * scale / density)),
						i32(math.ceil(MIN_WINDOW_HEIGHT * scale / density)),
					),
				)
				sdl_check(ttf.SetFontSizeDPI(font, font_points * scale, 96, 96))
				clay.ResetMeasureTextCache()
				painter_load_icons(&painter, scale)
				last_scale = scale
			}
			if !shown {
				sdl_check(sdl.ShowWindow(window))
				if !sdl.SyncWindow(
					window,
				) {fmt.eprintfln("window sizing is still pending: %s", string(sdl.GetError()))}
				sdl.PumpEvents()
				_ = theme_apply(&painter, sdl.GetSystemTheme())
				if !sdl.SetRenderVSync(renderer, 1) {
					fmt.eprintfln("cannot enable vsync: %s", string(sdl.GetError()))
				}
				shown = true
				continue // Query the configured size and scale before the first frame.
			}
			sdl_check(sdl.GetRenderOutputSize(renderer, &width, &height))
			g = geometry(
				width,
				height,
				scale,
				font_points * (96.0 / 72.0),
				f32(ttf.GetFontHeight(font)) / scale,
				tab_count(&b),
				b.icons,
			)
			g.transfers = file_transfers_height(&b, g)
			if b.reveal {view_reveal(&b, g); b.reveal = false}
			if b.icons {painter_load_large_icons(&painter, scale)}
			preview_prepare(b.previews, &b, g)
			commands := layout(&b, g, &painter)
			if hover_update(&b, g) {commands = layout(&b, g, &painter)}
			cursor_update(hand, &b, g, text_cursor)
			if b.header.edit.active {path_edit_ime_area(&b.header.edit, g, window)}
			paint(&painter, commands, width, height)
			free_all(context.temp_allocator)
			dirty = false
			if smoke {
				vsync: c.int
				sdl_check(sdl.GetRenderVSync(renderer, &vsync))
				// SDL's software renderer can forward vsync to the window surface.
				if vsync == 0 && string(sdl.GetRendererName(renderer)) == "software" {
					surface_vsync: c.int
					if sdl.GetWindowSurfaceVSync(window, &surface_vsync) {vsync = surface_vsync}
				}
				fmt.printfln(
					"rendered %dx%d at scale %.2f with %s; vsync=%d; %d cached texts; font=%.2fpt",
					width,
					height,
					scale,
					string(sdl.GetRendererName(renderer)),
					vsync,
					painter.texts.count,
					font_points,
				)
				break
			}
		}
		event: sdl.Event
		timeout := ui_wait_timeout(&b, sdl.GetTicks())
		sdl.ClearError()
		if !sdl.WaitEventTimeout(&event, timeout) {
			if string(sdl.GetError()) != "" {fmt.eprintln(string(sdl.GetError())); return 1}
			continue
		}
		for {
			sdl_check(sdl.ConvertEventToRenderCoordinates(renderer, &event))
			if event.type == .SYSTEM_THEME_CHANGED {
				dirty = theme_apply(&painter, sdl.GetSystemTheme()) || dirty
			} else {
				dirty = handle_event(&b, &event, g, &running) || dirty
			}
			path_edit_sync_input(&b.header.edit, window, &password_input)
			cursor_update(hand, &b, g, text_cursor)
			if !sdl.PollEvent(&event) {break}
		}
	}
	return 0
}

main :: proc() {os.exit(run())}
