#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)
# Baut „Velar Core.app“ für Apple Silicon UND Intel (Universal) und eine DMG zum Weitergeben.
# Benötigt die Command Line Tools (xcode-select --install) oder Xcode, macOS 13+.
#
#   bash build_app.sh            → build/Velar Core.app  +  build/Velar Core <Version>.dmg
#   bash build_app.sh --native   → nur für diesen Mac (schneller), ohne DMG
set -euo pipefail
cd "$(dirname "$0")"

NAME="Velar Core"
VERSION=$(grep -A1 CFBundleShortVersionString Resources/Info.plist | grep -o '<string>[^<]*' | head -1 | sed 's/<string>//')
NATIVE=0
[ "${1:-}" = "--native" ] && NATIVE=1

# Keine Daten dieses Macs in der App: Compiler schreiben Quellpfade in die Programmdatei.
# Deshalb wird in einer Kopie unter /tmp gebaut statt im Benutzerordner (/Users/<Name>/…).
WORK="/tmp/velar-core-build"
echo "▸ Kopiere den Quellcode nach $WORK …"
mkdir -p "$WORK/src"
rsync -a --delete --exclude '/build/' --exclude '/.build/' --exclude '/.swiftpm/' --exclude '/.git/' \
      --exclude '.DS_Store' ./ "$WORK/src/"
SWIFT_ARGS=(--package-path "$WORK/src" -c release)

# baut für eine Prozessorart und gibt den Pfad der fertigen Programmdatei aus
build_arch() {
    local triple="$1-apple-macosx13.0"
    swift build "${SWIFT_ARGS[@]}" --triple "$triple" >&2 || return 1      # „if“ schaltet set -e ab: Fehler selbst melden
    echo "$(swift build "${SWIFT_ARGS[@]}" --triple "$triple" --show-bin-path)/VelarCore"
}

mkdir -p build/.bin
if [ $NATIVE = 1 ]; then
    echo "▸ Kompiliere für diesen Mac …"
    swift build "${SWIFT_ARGS[@]}"
    BIN="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)/VelarCore"
else
    echo "▸ Kompiliere für Apple Silicon …"
    BIN_ARM=$(build_arch arm64)
    echo "▸ Kompiliere für Intel …"
    if BIN_X86=$(build_arch x86_64); then
        BIN="build/.bin/$NAME"
        lipo -create -output "$BIN" "$BIN_ARM" "$BIN_X86"
    else
        echo "⚠︎  Der Intel-Teil ließ sich nicht bauen – die App läuft dann nur auf Apple Silicon." >&2
        BIN="$BIN_ARM"
    fi
fi

APP="build/$NAME.app"
echo "▸ Erzeuge $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"

echo "▸ Entferne Debug-Verweise und prüfe auf Pfade dieses Macs …"
strip -S -x "$APP/Contents/MacOS/$NAME"                              # Verweise auf die Objektdateien (Build-Pfade)
if LC_ALL=C grep -a -q -F "$HOME/" "$APP/Contents/MacOS/$NAME"; then
    if [ $NATIVE = 0 ]; then
        echo "✗  Die Programmdatei enthält noch einen Pfad aus deinem Benutzerordner ($HOME). Abbruch – so nicht weitergeben." >&2
        exit 1
    fi
    echo "⚠︎  Die Programmdatei enthält einen Pfad aus deinem Benutzerordner. Für den eigenen Mac egal, nicht weitergeben." >&2
fi

echo "▸ Icon …"
# iconutil (Teil von macOS) baut das Icon aus den PNGs; sonst die mitgelieferte AppIcon.icns
if ! iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

echo "▸ Lizenz und Infos …"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"                     # GPL-Text, aus der App heraus zu öffnen
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.txt"   # Fremdcode (libebur128, MIT)
if [ -f Resources/AboutPhoto.png ]; then cp Resources/AboutPhoto.png "$APP/Contents/Resources/AboutPhoto.png"; fi   # optionales Foto im Info-Fenster

echo "▸ Signiere (ad hoc) …"
codesign --force --deep --sign - "$APP"
touch "$APP"                      # Finder und Dock zeigen das neue Icon sofort
ARCHS=$(lipo -archs "$APP/Contents/MacOS/$NAME")

DMG=""
if [ $NATIVE = 0 ]; then
    echo "▸ Erzeuge DMG zum Weitergeben …"
    STAGE="build/.dmg"
    rm -rf "$STAGE"
    mkdir -p "$STAGE"
    ditto "$APP" "$STAGE/$NAME.app"                              # Signatur und Icon bleiben erhalten
    ln -s /Applications "$STAGE/Applications"                    # im Finder: „Programme“ – App einfach hineinziehen
    cp Resources/Installation.txt "$STAGE/Read Me – Installation.txt"
    cp LICENSE "$STAGE/License (GPL-3.0).txt"
    cp THIRD_PARTY_NOTICES.md "$STAGE/Third-Party Notices.txt"
    DMG="build/$NAME $VERSION.dmg"
    rm -f "$DMG"
    hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
    rm -rf "$STAGE"
fi

echo
echo "Fertig: $APP   (Prozessoren: $ARCHS – arm64 = Apple Silicon, x86_64 = Intel)"
[ -n "$DMG" ] && echo "Zum Weitergeben: $DMG"
echo "Selbst installieren:  cp -R \"$APP\" /Applications/"
