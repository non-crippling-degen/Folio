// SPDX-License-Identifier: GPL-3.0-or-later
//
// In-process Libretro host. Libretro callbacks carry no context pointer and a
// core keeps global state, so the host is a singleton that runs one game at a
// time.
//
// Threading contract:
//   - folioOpen, folioRunFrame, folioFlushSave and folioClose must all be
//     called from the same OS thread. Apple Silicon JIT write protection is
//     per thread, and cores assume the thread that initialised them.
//   - folioSet* may be called from any thread.
//   - folioVideoAcquire must always be called from one thread (the renderer).
//   - folioAudioRead must always be called from one thread (the audio render
//     thread), and only between a successful folioOpen and folioClose.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#define FOLIO_MAX_SCREENS 2
#define FOLIO_VIDEO_BUFFERS 4
// Bytes reserved for one screen in one video buffer. Page aligned.
#define FOLIO_SCREEN_BYTES 1048576

typedef struct {
  int32_t x, y, width, height;
} FolioRect;

typedef struct {
  const char *corePath;
  // Case-insensitive substring the core's library_name must contain.
  const char *nameMatch;
  const char *gamePath;
  const char *systemDirectory;
  const char *saveDirectory;
  // Raw cartridge save the host loads and persists. NULL when the core
  // manages its own saves.
  const char *sramPath;
  // Core log file. NULL logs warnings and errors to stderr.
  const char *logPath;
  // Core option overrides: key, value, key, value, ..., NULL.
  const char *const *options;
  // Size of the frame the core produces at native resolution, and where each
  // console screen sits inside it. Larger frames with the same aspect ratio
  // are sampled down to the native screens.
  int32_t referenceWidth, referenceHeight;
  int32_t screenCount;
  FolioRect screens[FOLIO_MAX_SCREENS];
  // Index of the touch screen, or -1.
  int32_t touchScreen;
  // A Vulkan implementation, MoltenVK, for a core that renders with Vulkan.
  // NULL refuses hardware rendering.
  const char *vulkanLibrary;
} FolioConfig;

typedef enum {
  FolioRunning = 0,
  // The core asked to shut down.
  FolioCoreStopped = 1,
  // The core produced a frame the configured screens cannot be cut from.
  FolioVideoUnsupported = 2,
  // The cartridge save could not be written.
  FolioSaveFailed = 3,
} FolioStatus;

// Loads the core and the game. Returns NULL on success, or a message that
// stays valid until the next folioOpen.
const char *folioOpen(const FolioConfig *config);
FolioStatus folioRunFrame(void);
// Writes the cartridge save if it changed. False when the write failed or the
// file was changed by someone else since it was loaded.
bool folioFlushSave(void);
void folioClose(void);

// "melonDS DS 1.4.0". Valid after folioOpen.
const char *folioCoreDescription(void);
double folioFrameRate(void);
double folioSampleRate(void);
uint64_t folioFrameCount(void);
uint64_t folioAudioUnderruns(void);

// Bit n is RETRO_DEVICE_ID_JOYPAD n.
void folioSetButtons(uint32_t joypadMask);
// Each axis is -32767...32767, down and right positive.
void folioSetSticks(int32_t leftX, int32_t leftY, int32_t rightX,
                    int32_t rightY);
// Position in native pixels on the touch screen. A negative x releases. A
// press shorter than one frame is still delivered for one frame.
void folioSetTouch(int32_t x, int32_t y);

// Process-lifetime, page-aligned XRGB8888 storage for one screen of one video
// buffer: FOLIO_SCREEN_BYTES long, rows of screen width * 4 bytes.
void *folioVideoStorage(int32_t buffer, int32_t screen);
// When the core renders with Vulkan, frames are not in folioVideoStorage:
// each screen of each video buffer is a Metal texture, an id<MTLTexture> the
// host owns, at the core's internal resolution. NULL otherwise, and before
// the first frame. The textures of a game are all created before its first
// frame is published and are destroyed by folioClose, so take them once
// folioVideoAcquire has returned a buffer and retain them.
void *folioVideoTexture(int32_t buffer, int32_t screen);
// Index of the newest complete buffer, or -1 before the first frame. The
// returned buffer and the one returned before it are not written to until two
// newer buffers have been acquired.
int32_t folioVideoAcquire(void);

// Fills count stereo frames at the core sample rate, stretched by at most
// 0.5% to keep the buffer level steady. Returns the frames that held audio;
// the rest are silence.
int32_t folioAudioRead(float *left, float *right, int32_t count);

#ifdef __cplusplus
}
#endif
