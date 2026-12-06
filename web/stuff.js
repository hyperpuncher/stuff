// Runs build/web/stuff.wasm: the desktop UI compiled for wasi_wasm32. This file
// implements the SDL3 and SDL_ttf calls that the shared UI code makes, with a
// 2D canvas, and turns DOM input into SDL events. Constants and offsets below
// follow vendor:sdl3 for a 32-bit target.

const EVENT = {
	KEY_DOWN: 0x300,
	TEXT_INPUT: 0x303,
	MOUSE_MOTION: 0x400,
	MOUSE_BUTTON_DOWN: 0x401,
	MOUSE_BUTTON_UP: 0x402,
	MOUSE_WHEEL: 0x403,
	WINDOW_MOUSE_LEAVE: 0x20d,
	WINDOW_FOCUS_LOST: 0x20f,
	WINDOW_PIXEL_SIZE_CHANGED: 0x207,
	SYSTEM_THEME_CHANGED: 0x108,
};
const KEYS = {
	Enter: 13,
	Escape: 27,
	Backspace: 8,
	Tab: 9,
	Delete: 127,
	Insert: 0x40000049,
	Home: 0x4000004a,
	End: 0x4000004d,
	PageUp: 0x4000004b,
	PageDown: 0x4000004e,
	ArrowRight: 0x4000004f,
	ArrowLeft: 0x40000050,
	ArrowDown: 0x40000051,
	ArrowUp: 0x40000052,
};
const MOD = {shift: 1, ctrl: 64, alt: 256, gui: 1024};
const CURSORS = {0: "default", 1: "text", 11: "pointer"};
const FOLDERS = {0: "", 1: "Desktop/", 2: "Documents/", 3: "Downloads/", 4: "Music/", 5: "Pictures/", 10: "Videos/"};
const FONT_FAMILY = 'ui-monospace, "Cascadia Mono", "JetBrains Mono", Menlo, Consolas, "DejaVu Sans Mono", monospace';

export async function start(canvas, url = "stuff.wasm") {
	const ctx = canvas.getContext("2d");
	const utf8 = new TextDecoder();
	const encoder = new TextEncoder();
	let wasm; // instance exports
	const view = () => new DataView(wasm.memory.buffer);
	const bytes = (ptr, len) => new Uint8Array(wasm.memory.buffer, ptr, len);
	const string = (ptr, len) => utf8.decode(bytes(ptr, len).slice());
	const cstring = (ptr) => {
		const all = new Uint8Array(wasm.memory.buffer);
		let end = ptr;
		while (all[end]) end++;
		return string(ptr, end - ptr);
	};
	const alloc = (size) => wasm.web_alloc(size);
	const allocString = (value) => {
		const data = encoder.encode(value);
		const ptr = alloc(data.length + 1);
		bytes(ptr, data.length + 1).set([...data, 0]);
		return ptr;
	};
	const rgba = (r, g, b, a) => `rgb(${r} ${g} ${b} / ${a / 255})`;

	// Handles are small integers for JS objects, or wasm pointers when the
	// shared code reads the struct itself (ttf.Text, sdl.Surface).
	const objects = new Map();
	let nextHandle = 1;
	const handle = (value) => {
		objects.set(nextHandle, value);
		return nextHandle++;
	};

	// Canvas pixels per CSS pixel. Measured from the canvas, because
	// devicePixelRatio can disagree with the device pixel box size.
	let pixelRatio = devicePixelRatio;
	let drawColor = "black";
	let scheduled = false;
	let clipboard = "";
	let clipboardData = 0;
	let textInput = false;
	let cursor = 0;
	let mods = 0;
	let wheel = 0;
	const font = {px: 14, generation: 1, ascent: 0, height: 0};
	const setFont = (px) => {
		font.px = px;
		font.generation++;
		ctx.font = `${px}px ${FONT_FAMILY}`;
		const metrics = ctx.measureText("Mg");
		font.ascent = Math.ceil(metrics.fontBoundingBoxAscent);
		font.height = font.ascent + Math.ceil(metrics.fontBoundingBoxDescent);
	};
	const width = (value) => {
		ctx.font = `${font.px}px ${FONT_FAMILY}`;
		return Math.ceil(ctx.measureText(value).width);
	};
	const resetClip = () => {
		ctx.restore();
		ctx.save();
	};
	const tinted = (texture) => {
		const key = texture.color.join();
		if (key === "255,255,255" || !texture.image) return texture.image;
		if (texture.tintKey !== key) {
			const out = new OffscreenCanvas(texture.width, texture.height);
			const g = out.getContext("2d");
			g.drawImage(texture.image, 0, 0, texture.width, texture.height);
			g.globalCompositeOperation = "source-in";
			g.fillStyle = rgba(...texture.color, 255);
			g.fillRect(0, 0, texture.width, texture.height);
			texture.tint = out;
			texture.tintKey = key;
		}
		return texture.tint;
	};
	const drawTexture = (id, dst, angle = 0) => {
		const texture = objects.get(id);
		const image = texture && tinted(texture);
		if (!image) return;
		const v = view();
		const [x, y, w, h] = [0, 4, 8, 12].map((o) => v.getFloat32(dst + o, true));
		if (!angle) return ctx.drawImage(image, x, y, w, h);
		ctx.save();
		ctx.translate(x + w / 2, y + h / 2);
		ctx.rotate((angle * Math.PI) / 180);
		ctx.drawImage(image, -w / 2, -h / 2, w, h);
		ctx.restore();
	};
	const schedule = () => {
		if (scheduled) return;
		scheduled = true;
		requestAnimationFrame(() => {
			scheduled = false;
			let wait;
			try {
				wait = wasm.web_frame();
			} catch (error) {
				document.body.dataset.error = error.stack ?? String(error);
				throw error;
			}
			if (wait >= 0) setTimeout(schedule, wait);
		});
	};

	const dropClipboardData = () => {
		if (clipboardData) wasm.web_free(clipboardData);
		clipboardData = 0;
	};
	const clipboardMime = () => {
		const v = view();
		const uri = v.getUint32(clipboardData, true);
		const gnome = v.getUint32(clipboardData + 4, true);
		const data = bytes(clipboardData + 8, uri + gnome).slice();
		return {
			"text/uri-list": data.subarray(0, uri),
			"x-special/gnome-copied-files": data.subarray(uri),
			"application/x-kde-cutselection": encoder.encode("0"),
		};
	};

	const sdl = {
		SDL_Init: () => true,
		TTF_Init: () => true,
		SDL_GetError: () => allocString(""),
		SDL_GetTicks: () => BigInt(Math.floor(performance.now())),
		SDL_malloc: (size) => alloc(size),
		SDL_free: (ptr) => wasm.web_free(ptr),
		SDL_CreateWindowAndRenderer: (_title, _w, _h, _flags, window, renderer) => {
			view().setUint32(window, handle("window"), true);
			view().setUint32(renderer, handle("renderer"), true);
			return true;
		},
		SDL_GetWindowDisplayScale: () => pixelRatio,
		SDL_GetWindowPixelDensity: () => pixelRatio,
		SDL_GetRenderOutputSize: (_renderer, w, h) => {
			view().setInt32(w, canvas.width, true);
			view().setInt32(h, canvas.height, true);
			return true;
		},
		SDL_GetSystemTheme: () => (matchMedia("(prefers-color-scheme: light)").matches ? 1 : 2),
		SDL_GetUserFolder: (folder) => (folder in FOLDERS ? allocString(`/home/user/${FOLDERS[folder]}`) : 0),
		SDL_TimeToDateTime: (ns, out, local) => {
			const d = new Date(Number(ns / 1000000n));
			const fields = local
				? [d.getFullYear(), d.getMonth() + 1, d.getDate(), d.getHours(), d.getMinutes(), d.getSeconds()]
				: [d.getUTCFullYear(), d.getUTCMonth() + 1, d.getUTCDate(), d.getUTCHours(), d.getUTCMinutes(), d.getUTCSeconds()];
			const offset = local ? -d.getTimezoneOffset() * 60 : 0;
			[...fields, Number(ns % 1000000000n), local ? d.getDay() : d.getUTCDay(), offset].forEach((value, i) =>
				view().setInt32(out + 4 * i, value, true),
			);
			return true;
		},

		// Input state.
		SDL_GetModState: () => mods,
		SDL_StartTextInput: () => (textInput = true),
		SDL_StartTextInputWithProperties: () => (textInput = true),
		SDL_StopTextInput: () => !(textInput = false),
		SDL_TextInputActive: () => textInput,
		SDL_SetTextInputArea: () => true,
		SDL_CreateProperties: () => 1,
		SDL_DestroyProperties: () => {},
		SDL_SetNumberProperty: () => true,
		SDL_SetBooleanProperty: () => true,
		SDL_CreateSystemCursor: (id) => id + 1,
		SDL_GetDefaultCursor: () => 1,
		SDL_GetCursor: () => cursor,
		SDL_SetCursor: (id) => {
			cursor = id;
			canvas.style.cursor = CURSORS[id - 1] ?? "default";
			return true;
		},

		// The page keeps its own copy, so paste works without a permission prompt.
		SDL_SetClipboardText: (ptr) => {
			dropClipboardData();
			clipboard = cstring(ptr);
			navigator.clipboard?.writeText(clipboard).catch(() => {});
			return true;
		},
		SDL_HasClipboardText: () => clipboard !== "",
		SDL_GetClipboardText: () => allocString(clipboard),
		// Copied files: the block starts with the URI and GNOME list lengths,
		// followed by both lists (see File_Clipboard in clipboard.odin).
		SDL_SetClipboardData: (_callback, _cleanup, userdata) => {
			dropClipboardData();
			clipboard = "";
			clipboardData = userdata;
			return true;
		},
		SDL_HasClipboardData: (mime) => clipboardData !== 0 && cstring(mime) in clipboardMime(),
		SDL_GetClipboardData: (mime, size) => {
			const value = clipboardData ? clipboardMime()[cstring(mime)] : undefined;
			if (value === undefined) return 0;
			view().setUint32(size, value.length, true);
			const ptr = alloc(value.length + 1);
			bytes(ptr, value.length + 1).set([...value, 0]);
			return ptr;
		},

		// Surfaces are wasm structs: flags, format, w, h, pitch, pixels, refcount, reserved.
		SDL_CreateSurface: (w, h) => {
			const surface = alloc(32);
			const pixels = alloc(w * h * 4);
			bytes(surface, 32).fill(0);
			bytes(pixels, w * h * 4).fill(0);
			const v = view();
			v.setInt32(surface + 8, w, true);
			v.setInt32(surface + 12, h, true);
			v.setInt32(surface + 16, w * 4, true);
			v.setUint32(surface + 20, pixels, true);
			return surface;
		},
		SDL_DestroySurface: (surface) => {
			const svg = objects.get(surface);
			objects.delete(surface);
			if (!svg) wasm.web_free(view().getUint32(surface + 20, true));
			wasm.web_free(surface);
		},
		SDL_IOFromConstMem: (ptr, size) => handle(string(ptr, size)),
		SDL_CloseIO: (io) => objects.delete(io),
		SDL_CreateTextureFromSurface: (_renderer, surface) => {
			const v = view();
			const w = v.getInt32(surface + 8, true);
			const h = v.getInt32(surface + 12, true);
			const texture = {width: w, height: h, color: [255, 255, 255], image: null};
			const svg = objects.get(surface);
			if (svg) {
				const sized = svg.replace(/width="24" height="24"/, `width="${w}" height="${h}"`);
				const image = new Image(w, h);
				image.src = URL.createObjectURL(new Blob([sized], {type: "image/svg+xml"}));
				image.decode().then(() => {
					texture.image = image;
					wasm.web_invalidate();
					schedule();
				});
			} else {
				const canvasImage = new OffscreenCanvas(w, h);
				const data = new ImageData(new Uint8ClampedArray(bytes(v.getUint32(surface + 20, true), w * h * 4)), w, h);
				canvasImage.getContext("2d").putImageData(data, 0, 0);
				texture.image = canvasImage;
			}
			return handle(texture);
		},
		SDL_DestroyTexture: (id) => objects.delete(id),
		SDL_SetTextureColorMod: (id, r, g, b) => {
			objects.get(id).color = [r, g, b];
			return true;
		},
		SDL_SetTextureBlendMode: () => true,

		// Drawing. Blending is always on; paint never turns it off.
		SDL_SetRenderDrawBlendMode: () => true,
		SDL_SetRenderDrawColor: (_renderer, r, g, b, a) => {
			drawColor = rgba(r, g, b, a);
			return true;
		},
		SDL_RenderClear: () => {
			resetClip();
			ctx.fillStyle = drawColor;
			ctx.fillRect(0, 0, canvas.width, canvas.height);
			return true;
		},
		SDL_RenderFillRect: (_renderer, rect) => {
			const v = view();
			ctx.fillStyle = drawColor;
			ctx.fillRect(...[0, 4, 8, 12].map((o) => v.getFloat32(rect + o, true)));
			return true;
		},
		SDL_SetRenderClipRect: (_renderer, rect) => {
			resetClip();
			if (rect) {
				const v = view();
				ctx.beginPath();
				ctx.rect(...[0, 4, 8, 12].map((o) => v.getInt32(rect + o, true)));
				ctx.clip();
			}
			return true;
		},
		// paint_rounded_rectangle sends a center, an inner ring, and an outer
		// ring with zero alpha. Canvas antialiasing replaces the alpha fringe,
		// so fill the path halfway between the two rings.
		SDL_RenderGeometry: (_renderer, _texture, vertices, count) => {
			const v = view();
			const vertex = (i) => {
				const at = vertices + 32 * i;
				return [0, 4, 8, 12, 16, 20].map((o) => v.getFloat32(at + o, true));
			};
			const ring = (count - 1) / 2;
			const [, , r, g, b, a] = vertex(1);
			ctx.beginPath();
			for (let i = 1; i <= ring; i++) {
				const inner = vertex(i);
				const outer = vertex(i + ring);
				ctx.lineTo((inner[0] + outer[0]) / 2, (inner[1] + outer[1]) / 2);
			}
			ctx.fillStyle = rgba(r * 255, g * 255, b * 255, a * 255);
			ctx.fill();
			return true;
		},
		SDL_RenderTexture: (_renderer, id, _src, dst) => (drawTexture(id, dst), true),
		SDL_RenderTextureRotated: (_renderer, id, _src, dst, angle) => (drawTexture(id, dst, angle), true),
		SDL_RenderPresent: () => true,

		// Fonts. One monospace font; sizes follow TTF_SetFontSizeDPI.
		TTF_OpenFont: (_name, points) => (setFont((points * 96) / 72), 1),
		TTF_SetFontSizeDPI: (_font, points, dpi) => (setFont((points * dpi) / 72), true),
		TTF_GetFontGeneration: () => font.generation,
		TTF_GetFontHeight: () => font.height,
		TTF_CreateRendererTextEngine: () => 1,
		TTF_GetStringSize: (_font, ptr, length, w, h) => {
			const v = view();
			v.setInt32(w, width(string(ptr, length)), true);
			v.setInt32(h, font.height, true);
			return true;
		},
		// The longest prefix, in bytes, that fits within maxWidth.
		TTF_MeasureString: (_font, ptr, length, maxWidth, measuredWidth, measuredLength) => {
			const value = string(ptr, length);
			let fitted = 0;
			let fittedWidth = 0;
			let prefix = "";
			for (const char of value) {
				prefix += char;
				const w = width(prefix);
				if (w > maxWidth) break;
				fitted += encoder.encode(char).length;
				fittedWidth = w;
			}
			const v = view();
			v.setInt32(measuredWidth, fittedWidth, true);
			v.setUint32(measuredLength, fitted, true);
			return true;
		},
		// ttf.Text is a wasm struct whose first field is the NUL-terminated text.
		TTF_CreateText: (_engine, _font, ptr, length) => {
			const text = alloc(16);
			bytes(text, 16).fill(0);
			view().setUint32(text, allocString(string(ptr, length)), true);
			objects.set(text, {color: "white"});
			return text;
		},
		TTF_SetTextString: (text, ptr, length) => {
			wasm.web_free(view().getUint32(text, true));
			view().setUint32(text, allocString(string(ptr, length)), true);
			return true;
		},
		TTF_SetTextColor: (text, r, g, b, a) => {
			objects.get(text).color = rgba(r, g, b, a);
			return true;
		},
		TTF_DrawRendererText: (text, x, y) => {
			ctx.font = `${font.px}px ${FONT_FAMILY}`;
			ctx.fillStyle = objects.get(text).color;
			ctx.fillText(cstring(view().getUint32(text, true)), x, y + font.ascent);
			return true;
		},
		TTF_DestroyText: (text) => {
			wasm.web_free(view().getUint32(text, true));
			wasm.web_free(text);
			objects.delete(text);
		},
	};

	// Odin's wasi runtime needs a clock, random bytes, and stderr. The demo has
	// no files, so every other call fails.
	const wasi = new Proxy(
		{
			fd_write: (fd, iovs, count, written) => {
				const v = view();
				let out = "";
				let total = 0;
				for (let i = 0; i < count; i++) {
					const ptr = v.getUint32(iovs + 8 * i, true);
					const len = v.getUint32(iovs + 8 * i + 4, true);
					out += string(ptr, len);
					total += len;
				}
				(fd === 2 ? console.error : console.log)(out.trimEnd());
				v.setUint32(written, total, true);
				return 0;
			},
			clock_time_get: (id, _precision, out) => {
				const ms = id === 0 ? Date.now() : performance.now();
				view().setBigUint64(out, BigInt(Math.round(ms * 1e6)), true);
				return 0;
			},
			random_get: (ptr, len) => (crypto.getRandomValues(bytes(ptr, len)), 0),
			args_sizes_get: (count, size) => {
				view().setUint32(count, 0, true);
				view().setUint32(size, 0, true);
				return 0;
			},
			args_get: () => 0,
		},
		{get: (target, name) => target[name] ?? (() => 52)}, // ENOSYS
	);

	// Demo previews: one texture per asset, shared by every file that uses it.
	// The shared grid reads texture.w and texture.h, so each is a wasm struct.
	const previews = new Map();
	const preview = (name) => {
		if (previews.has(name)) return previews.get(name);
		previews.set(name, 0);
		const image = new Image();
		image.src = new URL(`demo/${name}`, import.meta.url).href;
		image.decode().then(
			() => {
				const scale = Math.min(1, 256 / Math.max(image.naturalWidth, image.naturalHeight));
				const w = Math.round(image.naturalWidth * scale);
				const h = Math.round(image.naturalHeight * scale);
				const texture = alloc(16);
				bytes(texture, 16).fill(0);
				view().setInt32(texture + 4, w, true);
				view().setInt32(texture + 8, h, true);
				objects.set(texture, {width: w, height: h, color: [255, 255, 255], image});
				previews.set(name, texture);
				wasm.web_invalidate();
				schedule();
			},
			() => console.error(`cannot load demo/${name}`),
		);
		return 0;
	};

	const imports = {
		demo: {demo_preview: (ptr, len) => preview(string(ptr, len))},
		wasi_snapshot_preview1: wasi,
		sdl3: sdl,
		env: {exp: Math.exp},
		"system:SDL3_image": {
			IMG_LoadSizedSVG_IO: (io, w, h) => {
				const surface = alloc(32);
				bytes(surface, 32).fill(0);
				view().setInt32(surface + 8, w, true);
				view().setInt32(surface + 12, h, true);
				objects.set(surface, objects.get(io));
				return surface;
			},
		},
	};
	const {instance} = await WebAssembly.instantiateStreaming(fetch(url), imports);
	wasm = instance.exports;
	ctx.save();
	wasm._start();

	// Events are written into one reused sdl.Event in wasm memory.
	const event = alloc(128);
	const send = (type, fill) => {
		bytes(event, 128).fill(0);
		const v = view();
		v.setUint32(event, type, true);
		v.setBigUint64(event + 8, BigInt(Math.round(performance.now() * 1e6)), true);
		fill?.(v);
		wasm.web_event(event);
		schedule();
	};
	const modifiers = (e) =>
		(e.shiftKey ? MOD.shift : 0) |
		(e.ctrlKey || e.metaKey ? MOD.ctrl : 0) |
		(e.altKey ? MOD.alt : 0);
	const point = (e) => [e.offsetX * pixelRatio, e.offsetY * pixelRatio];
	// Pointer events report detail 0, so count clicks like SDL: same button,
	// within 500 ms and a few pixels of the last press.
	let last = {button: -1, time: 0, x: 0, y: 0, clicks: 0};
	const button = (type, e) => {
		mods = modifiers(e);
		const [x, y] = point(e);
		if (type === EVENT.MOUSE_BUTTON_DOWN) {
			const near = Math.hypot(x - last.x, y - last.y) <= 4 * pixelRatio;
			const repeat = e.button === last.button && e.timeStamp - last.time < 500 && near;
			last = {button: e.button, time: e.timeStamp, x, y, clicks: repeat ? last.clicks + 1 : 1};
		}
		const clicks = last.clicks;
		send(type, (v) => {
			v.setUint8(event + 24, [1, 2, 3, 4, 5][e.button] ?? 1);
			v.setUint8(event + 25, type === EVENT.MOUSE_BUTTON_DOWN ? 1 : 0);
			v.setUint8(event + 26, clicks);
			v.setFloat32(event + 28, x, true);
			v.setFloat32(event + 32, y, true);
		});
	};

	canvas.addEventListener("pointermove", (e) => {
		const [x, y] = point(e);
		send(EVENT.MOUSE_MOTION, (v) => {
			v.setFloat32(event + 28, x, true);
			v.setFloat32(event + 32, y, true);
		});
	});
	canvas.addEventListener("pointerdown", (e) => {
		canvas.focus();
		canvas.setPointerCapture(e.pointerId);
		button(EVENT.MOUSE_BUTTON_DOWN, e);
		if (e.button !== 0) e.preventDefault();
	});
	canvas.addEventListener("pointerup", (e) => {
		button(EVENT.MOUSE_BUTTON_UP, e);
		if (e.button !== 0) e.preventDefault();
	});
	// Middle and side buttons belong to the app. Keep the browser from
	// starting autoscroll or leaving the page on mousedown, mouseup, or auxclick.
	for (const type of ["mousedown", "mouseup", "auxclick"]) {
		canvas.addEventListener(type, (e) => {
			if (e.button === 1 || e.button === 3 || e.button === 4) e.preventDefault();
		});
	}
	canvas.addEventListener("pointerleave", () => send(EVENT.WINDOW_MOUSE_LEAVE));
	canvas.addEventListener("contextmenu", (e) => e.preventDefault());
	canvas.addEventListener("blur", () => send(EVENT.WINDOW_FOCUS_LOST));
	canvas.addEventListener(
		"wheel",
		(e) => {
			e.preventDefault();
			mods = modifiers(e);
			const scale = e.deltaMode === WheelEvent.DOM_DELTA_LINE ? 40 / 3 : 1;
			// Desktop wheels send whole notches; group touchpad pixels the same way.
			wheel += e.deltaY * scale;
			const steps = Math.trunc(wheel / 40);
			wheel -= steps * 40;
			const dx = (e.deltaX * scale) / 40;
			if (!steps && !dx) return;
			const [x, y] = point(e);
			send(EVENT.MOUSE_WHEEL, (v) => {
				v.setFloat32(event + 24, dx, true);
				v.setFloat32(event + 28, -steps, true);
				v.setFloat32(event + 36, x, true);
				v.setFloat32(event + 40, y, true);
			});
		},
		{passive: false},
	);
	canvas.addEventListener("keydown", (e) => {
		mods = modifiers(e);
		const printable = e.key.length === 1 || [...e.key].length === 1;
		const key = KEYS[e.key] ?? (printable ? e.key.toLowerCase().codePointAt(0) : 0);
		if (key) {
			send(EVENT.KEY_DOWN, (v) => {
				v.setUint32(event + 28, key, true);
				v.setUint16(event + 32, mods, true);
				v.setUint8(event + 36, 1);
				v.setUint8(event + 37, e.repeat ? 1 : 0);
			});
			e.preventDefault();
		}
		if (printable && textInput && !(mods & (MOD.ctrl | MOD.alt))) {
			const text = allocString(e.key);
			send(EVENT.TEXT_INPUT, (v) => v.setUint32(event + 20, text, true));
			wasm.web_free(text);
		}
	});

	const theme = matchMedia("(prefers-color-scheme: light)");
	theme.addEventListener("change", () => send(EVENT.SYSTEM_THEME_CHANGED));
	new ResizeObserver(([entry]) => {
		const box = entry.devicePixelContentBoxSize?.[0];
		canvas.width = box ? box.inlineSize : Math.round(entry.contentRect.width * devicePixelRatio);
		canvas.height = box ? box.blockSize : Math.round(entry.contentRect.height * devicePixelRatio);
		pixelRatio = canvas.width / entry.contentRect.width;
		ctx.save(); // Resizing resets the context state, including its save stack.
		send(EVENT.WINDOW_PIXEL_SIZE_CHANGED);
	}).observe(canvas);

	wasm.web_start();
	schedule();
}
