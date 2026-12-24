#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds Folio.app and Folio.zip in the repository root.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --arch arm64
bin="$(swift build -c release --arch arm64 --show-bin-path)/Folio"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/Folio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Folio"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Folio.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/"
cp Sources/FolioCore/vendor/LICENSE "$app/Contents/Resources/Libretro-MIT.txt"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
# MoltenVK runs the 3DS core's Vulkan renderer on Metal. Without it Folio
# still works, drawing 3DS games in software.
mkdir "$app/Contents/Frameworks"
cp "$(Scripts/fetch-moltenvk.sh)" "$app/Contents/Frameworks/libMoltenVK.dylib"
chmod u+w "$app/Contents/Frameworks/libMoltenVK.dylib"
cp Resources/Apache-2.0.txt "$app/Contents/Resources/"
codesign -fs - --options runtime "$app/Contents/Frameworks/libMoltenVK.dylib"
# The hardened runtime is what a notarized release runs under, so local
# builds use it too and release-only failures show up early.
codesign -fs - --options runtime --entitlements Resources/Folio.entitlements "$app"
codesign --verify --strict "$app"
lipo -archs "$app/Contents/MacOS/Folio"
ditto --norsrc --noextattr --keepParent -c -k "$app" "$PWD/Folio.zip"
rm -rf "$PWD/Folio.app"
ditto --norsrc --noextattr "$app" "$PWD/Folio.app"
