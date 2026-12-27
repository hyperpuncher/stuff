set shell := ["bash", "-euo", "pipefail", "-c"]

pkg_arch := if arch() == "x86_64" { "x64" } else if arch() == "aarch64" { "arm64" } else { error("unsupported arch: " + arch()) }
deb_arch := if arch() == "x86_64" { "amd64" } else if arch() == "aarch64" { "arm64" } else { error("unsupported arch: " + arch()) }
vet_flags := "-vet -vet-cast -vet-style -vet-semicolon -vet-tabs -vet-atomic-access"

[private]
default:
	@just --list

# build the native binary (dev or release).
[group('build')]
[arg('profile', pattern='dev|release')]
build profile="dev": _dirs
	odin build src -out:build/stuff {{ if profile == "dev" { "-debug" } else { '-o:speed -source-code-locations:filename -no-rpath -extra-linker-flags:"-s"' } }}

# run the dev build on a folder.
[group('dev')]
dev folder=".": build
	./build/stuff {{quote(folder)}}

alias run := dev

# format Odin sources and shell scripts.
[group('dev')]
fmt:
	odinfmt src -w
	shfmt -w scripts packaging

# draw one frame without a desktop session.
[group('dev')]
smoke: build
	SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software ./build/stuff --smoke

# draw one frame in the current Wayland session.
[group('dev')]
smoke-wayland: build
	SDL_VIDEODRIVER=wayland ./build/stuff --smoke

# type-check and vet native and WASM targets.
[group('check')]
check:
	odin check src {{vet_flags}} -vet-packages:main
	odin check src -target:wasi_wasm32 {{vet_flags}} -vet-packages:main

# type-check and vet the linux_arm64 target.
[group('check')]
check-arm:
	odin check src {{vet_flags}} -vet-packages:main -target:linux_arm64

# run the headless unit and rendering test suite.
[group('check')]
test: _dirs
	SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software odin test src -out:build/stuff-tests -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

# exercise real drag negotiation in a private headless Wayland compositor (labwc).
[group('check')]
test-drag: _dirs
	odin test src -out:build/stuff-drag-tests -define:ODIN_TEST_THREADS=1 -define:NATIVE_WAYLAND_TESTS=true -define:ODIN_TEST_NAMES=main.native_wayland_file_drag

# time directory size scans over an isolated 16,384-file fixture.
[group('bench')]
bench-sizes: _dirs
	SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software odin test src -o:speed -out:build/stuff-size-bench -define:ODIN_TEST_THREADS=1 -define:SIZE_BENCH=true -define:ODIN_TEST_NAMES=main.directory_size_benchmark

# time folder loads and frames over a 20,000-entry fixture.
[group('bench')]
bench-ui: _dirs
	SDL_VIDEODRIVER=offscreen SDL_RENDER_DRIVER=opengl odin test src -o:speed -out:build/stuff-ui-bench -define:ODIN_TEST_THREADS=1 -define:UI_BENCH=true -define:ODIN_TEST_NAMES=main.ui_benchmark

# build the browser demo into build/web: the same UI over fake files.
[group('web')]
web:
	mkdir -p build/web
	odin build src -target:wasi_wasm32 -o:speed -out:build/web/stuff.wasm -define:SDL3_WASM_LIB=sdl3 -define:SDL3_TTF_WASM_LIB=sdl3
	cp -r web/index.html web/stuff.js web/demo build/web/
	cp assets/stuff.svg build/web/demo/stuff.svg

# serve the browser demo on http://localhost:8099.
[group('web')]
serve-web: web
	bunx serve build/web -l 8099

# build the release archive for the native architecture.
[group('packaging')]
bundle: (build "release")
	sh packaging/linux/bundle.sh build/release/stuff-linux-{{pkg_arch}}.tar.zst

# build a Debian/Ubuntu .deb package for the native architecture.
[group('packaging')]
deb version="0.0.0": (build "release")
	sh packaging/linux/deb.sh build/release/stuff-linux-{{deb_arch}}.deb {{quote(version)}} {{deb_arch}}

# lint packaging scripts, PKGBUILDs, and desktop entry.
[group('packaging')]
check-packaging:
	shellcheck packaging/linux/*.sh scripts/*.sh
	shellcheck --shell=bash --exclude=SC2034,SC2154 packaging/aur/stuff-bin/PKGBUILD.in packaging/aur/stuff-git/PKGBUILD
	desktop-file-validate assets/stuff.desktop

# build and verify Arch packages locally with makepkg and namcap.
[group('packaging')]
test-packaging:
	bash scripts/test-packaging.sh

[private]
_dirs:
	mkdir -p build
