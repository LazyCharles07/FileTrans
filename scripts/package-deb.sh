#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle=${1:-app/build/linux/x64/release/bundle}
test -x "$bundle/filetrans"
test -f "$bundle/lib/libfiletrans_core.so"
mkdir -p dist
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pkg="$work/deb"
mkdir -p "$pkg/DEBIAN" "$pkg/opt/filetrans" "$pkg/usr/bin" "$pkg/usr/share/applications" "$pkg/usr/share/icons/hicolor/scalable/apps"
cp -a "$bundle/." "$pkg/opt/filetrans/"
ln -s /opt/filetrans/filetrans "$pkg/usr/bin/filetrans"
cp scripts/filetrans.desktop "$pkg/usr/share/applications/"
cp scripts/filetrans.svg "$pkg/usr/share/icons/hicolor/scalable/apps/"
cat > "$pkg/DEBIAN/control" <<'CONTROL'
Package: filetrans
Version: 0.2.2
Architecture: amd64
Maintainer: FileTrans developers
Depends: libgtk-3-0 | libgtk-3-0t64, libstdc++6
Description: Local encrypted file transfers for Linux and Android
CONTROL
dpkg-deb --root-owner-group --build "$pkg" dist/FileTrans-amd64.deb
