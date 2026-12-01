#!/bin/sh
set -eu
cd "$(dirname "$0")"
dest="${1:-../Deemmer.app}"
case "$dest" in *.app) ;; *) echo "Expected a .app destination" >&2; exit 2 ;; esac
if [ -L "$dest" ]; then echo "Refusing to replace a symlink" >&2; exit 2; fi
if [ -e "$dest" ]; then
  existing_id=$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")
  [ "$existing_id" = "local.alex.deemmer" ] || { echo "Destination belongs to another application" >&2; exit 2; }
fi
parent=$(dirname "$dest")
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.deemmer-build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Deemmer.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp ../Deemmer.icns "$app/Contents/Resources/Deemmer.icns"
cp Info.plist "$app/Contents/Info.plist"
xcrun clang -target arm64-apple-macos13.0 -Os -Wall -Wextra -Werror -fobjc-arc \
  -framework AppKit -framework Foundation -framework IOKit -framework CoreGraphics main.m Monitor.m BuiltinDisplay.m -o "$app/Contents/MacOS/Deemmer"
if [ -n "${DEVELOPER_ID_APPLICATION:-}" ]; then
  codesign --force --sign "$DEVELOPER_ID_APPLICATION" --options runtime --timestamp "$app"
else
  codesign --force --sign - --options runtime "$app"
fi
codesign --verify --strict "$app"
xcrun clang -Wall -Wextra -Werror install-bundle.c -o "$stage/install-bundle"
"$stage/install-bundle" "$app" "$dest"
codesign --verify --strict "$dest"
