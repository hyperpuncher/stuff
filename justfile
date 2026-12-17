set shell := ["bash", "-euo", "pipefail", "-c"]
set lazy

pkg_arch := if arch() == "x86_64" { "x64" } else if arch() == "aarch64" { "arm64" } else { error("unsupported arch: " + arch()) }
clay_cpu_flags := if arch() == "x86_64" { "-march=x86-64 -mtune=generic" } else { "" }
clay_dir := if arch() == "aarch64" { "vendor/clay/linux-arm64" } else { "vendor/clay/linux" }
vet_flags := "-vet -vet-cast -vet-style -vet-semicolon -vet-tabs -vet-atomic-access"

default:
	@just --list

[arg('profile', pattern='dev|release')]
build profile="dev": _dirs
	odin build . -out:build/stuff {{ if profile == "dev" { "-debug" } else { '-o:speed -source-code-locations:filename -no-rpath -extra-linker-flags:"-s"' } }}

# build the release archive for the native architecture.
bundle: (build "release")
	sh packaging/linux/bundle.sh build/release/stuff-linux-{{pkg_arch}}.tar.zst

test-packaging:
	bash scripts/test-packaging.sh

check-packaging:
	shellcheck packaging/linux/*.sh scripts/*.sh
	shellcheck --shell=bash --exclude=SC2034,SC2154 packaging/aur/stuff-bin/PKGBUILD.in packaging/aur/stuff-git/PKGBUILD
	desktop-file-validate assets/stuff.desktop

check:
	odin check . {{vet_flags}} -vet-packages:main
	odin check . -target:wasi_wasm32 {{vet_flags}} -vet-packages:main

check-arm:
	odin check . {{vet_flags}} -vet-packages:main -target:linux_arm64

test: _dirs
	SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software odin test . -out:build/stuff-tests -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

# time directory size scans over an isolated 16,384-file fixture.
bench-sizes: _dirs
	SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software odin test . -o:speed -out:build/stuff-size-bench -define:ODIN_TEST_THREADS=1 -define:SIZE_BENCH=true -define:ODIN_TEST_NAMES=main.directory_size_benchmark

# time folder loads and frames over a 20,000-entry fixture.
bench-ui: _dirs
	SDL_VIDEODRIVER=offscreen SDL_RENDER_DRIVER=opengl odin test . -o:speed -out:build/stuff-ui-bench -define:ODIN_TEST_THREADS=1 -define:UI_BENCH=true -define:ODIN_TEST_NAMES=main.ui_benchmark

# exercise real drag negotiation in a private headless Wayland compositor (labwc).
test-drag: _dirs
	odin test . -out:build/stuff-drag-tests -define:ODIN_TEST_THREADS=1 -define:NATIVE_WAYLAND_TESTS=true -define:ODIN_TEST_NAMES=main.native_wayland_file_drag

fmt:
	odinfmt . -w
	shfmt -w scripts packaging

dev folder=".": build
	./build/stuff {{quote(folder)}}

alias run := dev

# draw one frame without a desktop session.
smoke: build
	SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software ./build/stuff --smoke

# draw one frame in the current Wayland session.
smoke-wayland: build
	SDL_VIDEODRIVER=wayland ./build/stuff --smoke

# explicitly rebuild the vendored Clay archive for the native architecture.
clay: _dirs
	mkdir -p {{clay_dir}}
	cc -std=c99 -O3 -fPIC {{clay_cpu_flags}} -DCLAY_IMPLEMENTATION -x c -c vendor/clay/clay.h -o build/clay.o
	ar rcsD {{clay_dir}}/clay.a build/clay.o

# build the browser demo into build/web: the same UI over fake files.
web:
	mkdir -p build/web vendor/clay/wasm
	clang --target=wasm32 -nostdlib -std=c99 -O3 -mbulk-memory -DCLAY_IMPLEMENTATION -x c -c vendor/clay/clay.h -o vendor/clay/wasm/clay.o
	odin build . -target:wasi_wasm32 -o:speed -out:build/web/stuff.wasm -define:SDL3_WASM_LIB=sdl3 -define:SDL3_TTF_WASM_LIB=sdl3
	cp -r web/index.html web/stuff.js web/demo build/web/

# serve the browser demo on http://localhost:8099.
serve-web: web
	bunx serve build/web -l 8099

[private]
_dirs:
	mkdir -p build
