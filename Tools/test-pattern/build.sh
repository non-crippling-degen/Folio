#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds pattern.c into TestPattern.3dsx with the Xcode toolchain alone, no
# 3DS SDK: clang compiles one position-independent function for ARM, and the
# few lines of Python below wrap its code in a 3DSX file.
#   Tools/test-pattern/build.sh [output folder, default the current one]
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$PWD}"
object=$(mktemp)
trap 'rm -f "$object"' EXIT
clang --target=armv6k-none-eabi -marm -mfloat-abi=soft -O2 -ffreestanding \
  -fno-builtin -fno-jump-tables -fno-unwind-tables -c "$here/pattern.c" -o "$object"
python3 - "$object" "$out/TestPattern.3dsx" <<'PY'
import struct, sys
elf = open(sys.argv[1], "rb").read()
shoff, = struct.unpack_from("<I", elf, 0x20)
shentsize, shnum, shstrndx = struct.unpack_from("<HHH", elf, 0x2e)
sections = [struct.unpack_from("<10I", elf, shoff + i * shentsize) for i in range(shnum)]
names = sections[shstrndx]
def name(section):
    start = names[4] + section[0]
    return elf[start:elf.index(b"\0", start)].decode()
code = b""
for section in sections:
    # The code must not need relocating, since nothing here does it.
    if name(section) == ".rel.text" and section[5]:
        sys.exit("pattern.c compiled to code that needs relocating")
    if name(section) == ".text":
        code = elf[section[4]:section[4] + section[5]]
    elif section[1] == 1 and section[2] & 2 and section[5]:
        sys.exit("pattern.c compiled to data outside its code: " + name(section))
if not code:
    sys.exit("No code")
page = 0x1000
code += b"\0" * (-len(code) % page)
# Header, three empty relocation tables, then code, read-only data and data.
header = struct.pack("<4sHHII4I", b"3DSX", 0x20, 8, 0, 0, len(code), page, page, 0)
open(sys.argv[2], "wb").write(header + b"\0" * 24 + code + b"\0" * (2 * page))
PY
echo "$out/TestPattern.3dsx"
