# stuff

lightweight file manager for linux

<picture>
	<source media="(prefers-color-scheme: dark)" srcset=".github/assets/demo-dark.webp">
	<source media="(prefers-color-scheme: light)" srcset=".github/assets/demo-light.webp">
	<img src=".github/assets/demo-dark.webp" alt="stuff demo showing /home/user in list view">
</picture>

## highlights

- ~1.5 MB native binary, no GTK or Qt
- fast on 20k+ file folders, zero idle CPU
- keyboard-first navigation (vim keys, shortcuts, instant search)
- background folder sizes, image previews, and archives (`.zip`, `.7z`, `.tar.zst`)
- drag-and-drop and drive mounting

## built with

- [odin](https://odin-lang.org/)
- [sdl3](https://www.libsdl.org/)
- [clay-odin](https://github.com/hyperpuncher/clay-odin)

## install

### arch

```sh
paru -S stuff-bin
```

```sh
paru -S stuff-git
```

### debian / ubuntu

download `stuff-linux-amd64.deb` (or `arm64`) from the [releases](https://github.com/hyperpuncher/stuff/releases) page (requires SDL3 in apt, e.g. Ubuntu 26.04+ / Debian testing):

```sh
sudo apt install ./stuff-linux-amd64.deb
```

## development

> requires odin, just, SDL3, SDL3_ttf, SDL3_image with SVG support, libarchive, libdbus, fontconfig, and glib2. mounting requires UDisks2 and a desktop authorization agent. tests use dbus-daemon.

```sh
just build
just run
just test
```
