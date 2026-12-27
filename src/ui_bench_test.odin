#+build linux
package main

import clay "../vendor/clay"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import sdl "vendor:sdl3"
import ttf "vendor:sdl3/ttf"

// Time folder loads and steady-state frames.
@(test)
ui_benchmark :: proc(t: ^testing.T) {
	if !#config(UI_BENCH, false) {return}
	if !sdl.Init({.VIDEO}) {testing.fail_now(t, string(sdl.GetError()))}
	defer sdl.Quit()
	if !ttf.Init() {testing.fail_now(t, string(sdl.GetError()))}
	defer ttf.Quit()
	window: ^sdl.Window
	renderer: ^sdl.Renderer
	if !sdl.CreateWindowAndRenderer("bench", 1280, 800, {.HIDDEN}, &window, &renderer) {
		testing.fail_now(t, string(sdl.GetError()))
	}
	defer sdl.DestroyWindow(window)
	defer sdl.DestroyRenderer(renderer)
	path := system_monospace_path()
	defer delete(path)
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	font := ttf.OpenFont(cpath, 14)
	defer ttf.CloseFont(font)
	engine := ttf.CreateRendererTextEngine(renderer)
	defer ttf.DestroyRendererTextEngine(engine)
	p := Painter {
		renderer = renderer,
		engine   = engine,
		font     = font,
	}
	defer painter_destroy(&p)
	painter_load_icons(&p, 1)
	clay.SetMaxElementCount(4096)
	memory := make([]u8, clay.MinMemorySize())
	defer delete(memory)
	clay.Initialize(
		clay.CreateArenaWithCapacityAndMemory(uint(len(memory)), raw_data(memory)),
		{1280, 800},
		{handler = clay_error},
	)
	defer clay.SetCurrentContext(nil)
	clay.SetMeasureTextFunction(measure_text, font)

	root, err := os.make_directory_temp("/tmp", "stuff-ui-bench-", context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer delete(root)
	defer os.remove_all(root)
	for i in 0 ..< 20_000 {
		name := fmt.tprintf("%s/entry %05d.txt", root, i)
		if i % 4 == 0 {
			_ = os.make_directory(name)
		} else {
			_ = os.write_entire_file(name, []u8{})
		}
		if i % 512 == 0 {free_all(context.temp_allocator)}
	}
	free_all(context.temp_allocator)

	b: Browser
	defer browser_destroy(&b)
	places_init(&b.places)
	load := time.tick_now()
	for _ in 0 ..< 10 {testing.expect(t, browser_load(&b, root) == nil); free_all(context.temp_allocator)}
	fmt.printfln("bench: browser_load 20k entries: %v", time.tick_since(load) / 10)
	b.size_service = size_start(1)

	g := geometry(1280, 800, 1)
	FRAMES :: #config(UI_BENCH_FRAMES, 600)
	// A hover sweep: the view is unchanged, only the hovered row moves.
	start := time.tick_now()
	for i in 0 ..< FRAMES {
		b.hovered = clay.ID("row", u32(b.visible[i % g.rows])).id
		_ = layout(&b, g, &p)
		free_all(context.temp_allocator)
	}
	fmt.printfln("bench: layout per frame (hover): %v", time.tick_since(start) / FRAMES)
	start = time.tick_now()
	for i in 0 ..< FRAMES {
		b.hovered = clay.ID("row", u32(b.visible[i % g.rows])).id
		paint(&p, layout(&b, g, &p), 1280, 800)
		free_all(context.temp_allocator)
	}
	fmt.printfln("bench: layout+paint per frame (hover): %v", time.tick_since(start) / FRAMES)
	start = time.tick_now()
	for i in 0 ..< FRAMES {
		b.first = (i * 7) % (len(b.visible) - g.rows)
		paint(&p, layout(&b, g, &p), 1280, 800)
		free_all(context.temp_allocator)
	}
	fmt.printfln("bench: layout+paint per frame (scroll): %v", time.tick_since(start) / FRAMES)
}
