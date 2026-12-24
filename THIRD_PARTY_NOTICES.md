# Third-party notices

Folio is licensed under GPL-3.0-or-later. See LICENSE.

## Included in this repository and in the app

The [Libretro API header](https://github.com/libretro/RetroArch/blob/master/libretro-common/include/libretro.h)
is distributed under the MIT license. Its original notice is preserved in
`Sources/FolioCore/vendor/libretro.h` and reproduced in
`Sources/FolioCore/vendor/LICENSE`, which the build copies into the app as
`Libretro-MIT.txt`. `libretro_vulkan.h`, beside it, comes from
[libretro-common](https://github.com/libretro/libretro-common) under the same
license and carries its own notice.

The [Vulkan headers](https://github.com/KhronosGroup/Vulkan-Headers), version
1.4.370, in `Sources/FolioCore/vendor/vulkan` and
`Sources/FolioCore/vendor/vk_video`, are copyright The Khronos Group Inc. and
offered under Apache-2.0 or MIT. Folio uses them under the Apache License 2.0.
Only the headers are used: Folio links no Vulkan library.

## Included in the app, not in this repository

[MoltenVK](https://github.com/KhronosGroup/MoltenVK) 1.4.2, copyright The
Brenwill Workshop Ltd. and contributors, is licensed under the Apache License
2.0. It implements Vulkan on Metal and is what lets the Nintendo 3DS core draw
with the graphics card. `Scripts/build-app.sh` puts the library from the
official release in the app as `Contents/Frameworks/libMoltenVK.dylib`. The
only change made to it is its code signature, which the build replaces with
the app's. `Scripts/fetch-moltenvk.sh` fetches it, pinned to that version and
its SHA-256. MoltenVK contains third-party
code of its own, among it SPIRV-Cross (Apache-2.0) and cereal (BSD 3-Clause).

The Apache License 2.0 is in `Resources/Apache-2.0.txt`, and in the app as
`Apache-2.0.txt`.

## Not included

Folio downloads [melonDS DS](https://github.com/libretro/melonds-ds) and
[Azahar](https://github.com/azahar-emu/azahar) from the Libretro build server
at the user's request, or loads a copy the user supplies. Both are licensed
under the GNU General Public License, version 3 or later. Their binaries and
sources are not part of this repository or of the app.

Cover images come from the
[Libretro thumbnail collection](https://github.com/libretro-thumbnails/libretro-thumbnails)
at the user's request and remain the property of their respective rights
holders.

Nintendo, Nintendo DS and Nintendo 3DS are trademarks of Nintendo. Folio is
not affiliated with or endorsed by Nintendo.
