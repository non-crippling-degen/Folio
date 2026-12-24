#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Prints the path of the MoltenVK library that goes into Folio.app.
#
# MoltenVK is not kept in this repository. The official release is fetched
# once into .build/moltenvk, pinned to a version and checked against the
# SHA-256 that release was published with. To use another copy, one built
# from source or installed by Homebrew for example, set FOLIO_MOLTENVK to its
# libMoltenVK.dylib. Nothing is fetched then.
set -eu
version=1.4.2
sha256=f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e
cd "$(dirname "$0")/.."
if [ -n "${FOLIO_MOLTENVK:-}" ]; then
  [ -f "$FOLIO_MOLTENVK" ] || { echo "FOLIO_MOLTENVK is not a file: $FOLIO_MOLTENVK" >&2; exit 1; }
  echo "$FOLIO_MOLTENVK"
  exit
fi
library="$PWD/.build/moltenvk/$version/libMoltenVK.dylib"
if [ ! -f "$library" ]; then
  stage=$(mktemp -d)
  trap 'rm -rf "$stage"' EXIT
  curl --fail --location --silent --show-error --output "$stage/MoltenVK.tar" \
    "https://github.com/KhronosGroup/MoltenVK/releases/download/v$version/MoltenVK-macos.tar"
  echo "$sha256  $stage/MoltenVK.tar" | shasum -a 256 --check --status || {
    echo "MoltenVK $version does not match its pinned checksum." >&2
    exit 1
  }
  tar -xf "$stage/MoltenVK.tar" -C "$stage"
  found=$(find "$stage" -path '*/dylib/macOS/libMoltenVK.dylib' | head -1)
  [ -n "$found" ] || { echo "MoltenVK $version has no macOS library where one was expected." >&2; exit 1; }
  mkdir -p "$(dirname "$library")"
  mv "$found" "$library"
fi
echo "$library"
