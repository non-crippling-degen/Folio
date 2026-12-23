#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/Folio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
cp vendor/LICENSE "$app/Contents/Resources/Libretro-MIT.txt"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
if [ -f Folio.icns ];then cp Folio.icns "$app/Contents/Resources/";fi
xcrun clang++ -arch arm64 -mmacosx-version-min=14.0 -std=c++17 -O2 -c Bridge.cpp -o .build/Bridge.o
xcrun swiftc -target arm64-apple-macosx14.0 -swift-version 5 -O -import-objc-header Bridge.h *.swift .build/Bridge.o -lc++ -o "$app/Contents/MacOS/Folio"
codesign -fs - --entitlements jit.plist "$app"
codesign --verify --strict "$app"
lipo -archs "$app/Contents/MacOS/Folio"

ditto --norsrc --noextattr --keepParent -c -k "$app" "$PWD/Folio.zip"
ditto --norsrc --noextattr "$app" "$PWD/Folio.app"
