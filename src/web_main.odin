#+build wasi
package main

// The page owns the frame loop. It calls web_start once, web_event for each
// SDL event it builds from DOM input, and web_frame on requestAnimationFrame.
// The same layout, input, and paint code as the desktop app runs in between.

import clay "../vendor/clay"
import "base:runtime"
import "core:c"
import sdl "vendor:sdl3"
import ttf "vendor:sdl3/ttf"

FONT_POINTS :: 14 * (72.0 / 96.0)

Web :: struct {
	browser:     Browser,
	painter:     Painter,
	window:      ^sdl.Window,
	hand, text:  ^sdl.Cursor,
	drop:        ^sdl.Cursor,
	storage:     Storage,
	sizes:       Size_Service,
	previews:    Preview_Service,
	geometry:    Geometry,
	scale:       f32,
	dirty:       bool,
	password:    bool,
	ctx:         runtime.Context,
	clay_memory: []u8,
}

web: Web

main :: proc() {}

// The page uses these for SDL objects that the shared code reads directly,
// such as text strings, surfaces, and clipboard buffers.
@(export)
web_alloc :: proc "c" (size: uint) -> rawptr {
	context = runtime.default_context()
	data, _ := runtime.mem_alloc(int(size))
	return raw_data(data)
}

@(export)
web_free :: proc "c" (data: rawptr) {
	context = runtime.default_context()
	free(data)
}

@(export)
web_start :: proc "c" () {
	context = runtime.default_context()
	web.ctx = context
	demo_init()
	b := &web.browser
	assert(sdl.Init({.VIDEO}))
	assert(ttf.Init())
	renderer: ^sdl.Renderer
	assert(
		sdl.CreateWindowAndRenderer(
			"stuff",
			960,
			640,
			{.RESIZABLE, .HIGH_PIXEL_DENSITY},
			&web.window,
			&renderer,
		),
	)
	font := ttf.OpenFont("monospace", FONT_POINTS)
	web.painter = {
		renderer = renderer,
		engine   = ttf.CreateRendererTextEngine(renderer),
		font     = font,
	}
	web.hand = sdl.CreateSystemCursor(.POINTER)
	web.text = sdl.CreateSystemCursor(.TEXT)
	web.drop = sdl.CreateSystemCursor(.MOVE)
	clay.SetMaxElementCount(4096)
	web.clay_memory = make([]u8, clay.MinMemorySize())
	clay.Initialize(
		clay.CreateArenaWithCapacityAndMemory(
			uint(len(web.clay_memory)),
			raw_data(web.clay_memory),
		),
		{960, 640},
		{handler = clay_error},
	)
	clay.SetMeasureTextFunction(measure_text, font)
	b.file_drag = new(File_Drag)
	b.file_drag.pressed = true // No compositor reports button state here.
	b.storage, b.size_service, b.previews = &web.storage, &web.sizes, &web.previews
	b.space = demo_space()
	free_all(context.temp_allocator)
	places_init(&b.places)
	assert(browser_load(b, DEMO_HOME) == nil)
	b.places.selected = max(0, places_active(&b.places, b.path))
	_ = theme_apply(&web.painter, sdl.GetSystemTheme())
	web.dirty = true
}

@(export)
web_event :: proc "c" (event: ^sdl.Event) {
	context = web.ctx
	b := &web.browser
	running := true
	if event.type == .SYSTEM_THEME_CHANGED {
		web.dirty = theme_apply(&web.painter, sdl.GetSystemTheme()) || web.dirty
	} else {
		web.dirty = handle_event(b, event, web.geometry, &running) || web.dirty
	}
	path_edit_sync_input(&b.header.edit, web.window, &web.password)
	if b.file_drag.source != nil {
		sdl_check(sdl.SetCursor(web.drop))
	} else {cursor_update(web.hand, b, web.geometry, web.text)}
	free_all(context.temp_allocator)
}

// Returns the wait in milliseconds before the next frame is needed, or -1.
@(export)
web_frame :: proc "c" () -> i32 {
	context = web.ctx
	b := &web.browser
	p := &web.painter
	now := sdl.GetTicks()
	web.dirty = demo_poll(b) || web.dirty
	if space := demo_space(); b.path != TRASH_PATH && space != b.space {
		b.space = space
		web.dirty = true
	}
	web.dirty = autoscroll_update(b, web.geometry, now) || web.dirty
	web.dirty = header_update(&b.header, now) || web.dirty
	web.dirty = path_edit_update(b, now) || web.dirty
	web.dirty = browser_message_update(b, now) || web.dirty
	web.dirty = archive_prompt_update(b) || web.dirty
	if web.dirty {
		scale := sdl.GetWindowDisplayScale(web.window)
		if scale != web.scale {
			sdl_check(ttf.SetFontSizeDPI(p.font, FONT_POINTS * scale, 96, 96))
			clay.ResetMeasureTextCache()
			painter_load_icons(p, scale)
			web.scale = scale
		}
		width, height: c.int
		sdl_check(sdl.GetRenderOutputSize(p.renderer, &width, &height))
		g := geometry(
			width,
			height,
			scale,
			FONT_POINTS * (96.0 / 72.0),
			f32(ttf.GetFontHeight(p.font)) / scale,
			tab_count(b),
			b.icons,
		)
		g.transfers = file_transfers_height(b, g)
		if b.reveal {view_reveal(b, g); b.reveal = false}
		web.geometry = g
		if b.icons {painter_load_large_icons(p, scale)}
		commands := layout(b, g, p)
		if hover_update(b, g) {commands = layout(b, g, p)}
		cursor_update(web.hand, b, g, web.text)
		if b.header.edit.active {path_edit_ime_area(&b.header.edit, g, web.window)}
		paint(p, commands, width, height)
		free_all(context.temp_allocator)
		web.dirty = false
	}
	wait := ui_wait_timeout(b, sdl.GetTicks())
	if len(demo.jobs) > 0 {wait = wait < 0 ? 16 : min(wait, 16)}
	return wait
}

// The page reports layout changes that are not input, such as a resize.
@(export)
web_invalidate :: proc "c" () {
	web.dirty = true
}
