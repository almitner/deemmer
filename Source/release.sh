#!/bin/sh
# DEVELOPER_ID_APPLICATION is a signing identity, NOTARY_PROFILE a Keychain profile.
set -eu
: "${DEVELOPER_ID_APPLICATION:?Set the Developer ID Application signing identity}"
: "${NOTARY_PROFILE:?Set the notarytool Keychain profile name}"
cd "$(dirname "$0")"
out="$(pwd)/../dist"
mkdir -p "$out"
stage=$(mktemp -d "$out/.release.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Deemmer.app"
sh build.sh "$app"
codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/submit.zip"
xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$NOTARY_PROFILE" --wait --output-format plist > "$stage/result.plist"
status=$(plutil -extract status raw "$stage/result.plist")
if [ "$status" != Accepted ]; then
  plutil -p "$stage/result.plist" >&2
  exit 1
fi
xcrun stapler staple "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
archive="Deemmer-$version-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$archive"
ditto -x -k "$stage/$archive" "$stage/check"
checked="$stage/check/Deemmer.app"
codesign --verify --strict --verbose "$checked"
xcrun stapler validate "$checked"
spctl --assess --type execute --verbose "$checked"
mv -f "$stage/$archive" "$out/$archive"
shasum -a 256 "$out/$archive"
