#!/bin/sh
set -eu
out=${1:?output .deb path required}
version=${2:?package version required}
arch=${3:?debian architecture required}

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

sh packaging/linux/install.sh "$stage" stuff
installed_kb=$(du -sk "$stage" | cut -f1)

mkdir -p "$stage/DEBIAN"
cat >"$stage/DEBIAN/control" <<EOF
Package: stuff
Version: ${version}
Section: utils
Priority: optional
Architecture: ${arch}
Installed-Size: ${installed_kb}
Depends: libc6, libdbus-1-3, libarchive13t64 | libarchive13, libsdl3-0, libsdl3-image0, libsdl3-ttf0, libwayland-client0, fontconfig, hicolor-icon-theme, udisks2
Recommends: xdg-desktop-portal
Maintainer: hyperpuncher <hyperpuncher@users.noreply.github.com>
Homepage: https://github.com/hyperpuncher/stuff
Description: lightweight native file manager
 Fast, minimal native file manager built with Odin, Clay, and SDL3.
EOF

mkdir -p "$(dirname "$out")"
dpkg-deb --root-owner-group --build "$stage" "$out"
