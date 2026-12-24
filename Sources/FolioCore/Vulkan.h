// SPDX-License-Identifier: GPL-3.0-or-later
//
// Hosts cores that render with Vulkan. The core draws both console screens
// into one image of its own. Each frame that image is cut, on the GPU, into
// one image per screen in a rotation the host owns, and those are exported as
// Metal textures for the renderer.
//
// Everything here runs on the emulation thread, except that a core may call
// the queue lock from threads of its own.
#pragma once
#include "FolioCore.h"
#include "libretro.h"

namespace vulkan {

// Loads the Vulkan implementation at `library` once per process. False when
// the path is null or it cannot be used.
bool load(const char *library);
// Takes the core's context negotiation interface. False if it is not one for
// Vulkan.
bool negotiate(const retro_hw_render_context_negotiation_interface *interface);
// Creates the instance and lets the core create the device. Returns null, or
// what went wrong.
const char *start();
// What RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE answers. Null before start.
const retro_hw_render_interface *interface();
// Cuts the image the core last set, `width` by `height`, into the screens of
// `buffer` and waits for the GPU to finish. `screens` are rectangles in a
// frame `referenceWidth` wide. False when the frame cannot be shown.
bool present(int buffer, unsigned width, unsigned height, int referenceWidth,
             const FolioRect *screens, int screenCount);
// An id<MTLTexture>, or null before the first frame.
void *texture(int buffer, int screen);
// Destroys everything start and present created. The core must have let go
// of the device.
void stop();

} // namespace vulkan
