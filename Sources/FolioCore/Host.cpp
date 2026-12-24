// SPDX-License-Identifier: GPL-3.0-or-later
#include "FolioCore.h"
#include "Vulkan.h"
#include "libretro.h"
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <fcntl.h>
#include <fstream>
#include <map>
#include <mutex>
#include <string>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

// ---------------------------------------------------------------------------
// State shared between threads. Atomics only.

std::atomic<uint32_t> buttons{0};
std::atomic<int32_t> sticks[4];
// Touch position packed as x << 32 | y, or -1. `touchLatched` keeps a press
// until a frame has seen it, so a tap shorter than a frame is not lost.
std::atomic<int64_t> touchNow{-1}, touchLatched{-1};
std::atomic<int> videoLatest{-1}, videoHeld0{-1}, videoHeld1{-1};
std::atomic<uint64_t> frameCount{0}, audioUnderruns{0};
std::atomic<unsigned> audioHead{0}, audioTail{0};
std::atomic<double> sampleRate{0}, frameRate{0};
std::atomic<bool> stopRequested{false}, videoUnsupported{false};

constexpr unsigned audioCapacity = 16384;
int16_t audioRing[audioCapacity * 2];

uint8_t *videoMemory() {
  static uint8_t *memory = [] {
    void *p = mmap(nullptr,
                   size_t(FOLIO_VIDEO_BUFFERS) * FOLIO_MAX_SCREENS *
                       FOLIO_SCREEN_BYTES,
                   PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    return p == MAP_FAILED ? nullptr : static_cast<uint8_t *>(p);
  }();
  return memory;
}

// ---------------------------------------------------------------------------
// Audio render thread state.

struct {
  double position = 0, level = 0;
  bool primed = false;
} playback;

// ---------------------------------------------------------------------------
// Log state. Cores log from their own threads, so this has a lock.

std::mutex logLock;
FILE *logFile = nullptr;
std::string lastCoreError, lastCoreMessage;

void logLine(retro_log_level level, const char *text) {
  static const char *names[] = {"debug", "info", "warn", "error"};
  size_t n = strlen(text);
  bool newline = n && text[n - 1] == '\n';
  std::lock_guard<std::mutex> guard(logLock);
  if (level >= RETRO_LOG_ERROR)
    lastCoreError.assign(text, newline ? n - 1 : n);
  if (!logFile && level < RETRO_LOG_WARN)
    return;
  FILE *out = logFile ? logFile : stderr;
  fprintf(out, "[%s] %s%s", names[std::min<int>(level, 3)], text,
          newline ? "" : "\n");
  if (level >= RETRO_LOG_WARN)
    fflush(out);
}

void RETRO_CALLCONV coreLog(retro_log_level level, const char *format, ...) {
  if (level < RETRO_LOG_INFO || !format)
    return;
  char text[2048];
  va_list arguments;
  va_start(arguments, format);
  vsnprintf(text, sizeof text, format, arguments);
  va_end(arguments);
  logLine(level, text);
}

void hostLog(retro_log_level level, const char *format, ...) {
  char text[2048];
  va_list arguments;
  va_start(arguments, format);
  vsnprintf(text, sizeof text, format, arguments);
  va_end(arguments);
  logLine(level, text);
}

// ---------------------------------------------------------------------------
// Core thread state.

struct Symbols {
  decltype(&retro_init) init;
  decltype(&retro_deinit) deinit;
  decltype(&retro_api_version) api_version;
  decltype(&retro_get_system_info) get_system_info;
  decltype(&retro_get_system_av_info) get_system_av_info;
  decltype(&retro_set_environment) set_environment;
  decltype(&retro_set_video_refresh) set_video_refresh;
  decltype(&retro_set_audio_sample) set_audio_sample;
  decltype(&retro_set_audio_sample_batch) set_audio_sample_batch;
  decltype(&retro_set_input_poll) set_input_poll;
  decltype(&retro_set_input_state) set_input_state;
  decltype(&retro_load_game) load_game;
  decltype(&retro_unload_game) unload_game;
  decltype(&retro_run) run;
  decltype(&retro_get_memory_data) get_memory_data;
  decltype(&retro_get_memory_size) get_memory_size;
};

// Cores are never unloaded: JIT cores leave signal handlers and executable
// mappings behind that outlive retro_deinit.
std::map<std::string, void *> loaded;
Symbols core;
bool isOpen = false;
std::string systemDirectory, saveDirectory, description, failure;
// Where to find Vulkan for a core that renders with it, or empty.
std::string vulkanLibrary;
// What a core that renders with Vulkan asked for, and whether its
// context_reset has run.
retro_hw_render_callback hardware;
bool contextLive = false;
std::map<std::string, std::string> options;
// Offered to cores that can render straight into frontend memory.
std::vector<uint32_t> softwareFrame;

int referenceWidth, referenceHeight, screenCount, touchScreen;
FolioRect screens[FOLIO_MAX_SCREENS];
int videoBack = 0;
int64_t touchSampled = -1;
unsigned framesSinceFlush = 0;

struct {
  std::string path;
  std::vector<uint8_t> written;
  bool managed = false, existed = false;
  struct stat original;
} save;

// Core option defaults in the three formats cores may announce them in. Values
// the frontend set explicitly win.
void adopt(const char *key, const char *value) {
  if (key && value)
    options.emplace(key, value);
}
void adopt(const retro_core_options_v2 *v2) {
  if (v2)
    for (auto d = v2->definitions; d && d->key; d++)
      adopt(d->key, d->default_value ? d->default_value : d->values[0].value);
}
void adopt(const retro_core_option_definition *d) {
  for (; d && d->key; d++)
    adopt(d->key, d->default_value ? d->default_value : d->values[0].value);
}
void adopt(const retro_variable *v) {
  // "Description; first|second": the first value is the default.
  for (; v && v->key; v++) {
    const char *start = v->value ? strchr(v->value, ';') : nullptr;
    if (!start)
      continue;
    start++;
    while (*start == ' ')
      start++;
    options.emplace(v->key, std::string(start, strcspn(start, "|")));
  }
}

bool RETRO_CALLCONV environment(unsigned command, void *data) {
  switch (command) {
  case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
  case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
    *(const char **)data = systemDirectory.c_str();
    return true;
  case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
    *(const char **)data = saveDirectory.c_str();
    return true;
  case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
    return *(retro_pixel_format *)data == RETRO_PIXEL_FORMAT_XRGB8888;
  case RETRO_ENVIRONMENT_SET_ROTATION:
    return *(unsigned *)data == 0;
  case RETRO_ENVIRONMENT_GET_CAN_DUPE:
  case RETRO_ENVIRONMENT_GET_JIT_CAPABLE:
    *(bool *)data = true;
    return true;
  case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
  case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
    *(bool *)data = false;
    return true;
  case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE:
    *(int *)data = 3;
    return true;
  case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
    *(unsigned *)data = 2;
    return true;
  case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
    ((retro_log_callback *)data)->log = coreLog;
    return true;
  case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
    return true;
  case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES:
    *(uint64_t *)data = (1 << RETRO_DEVICE_JOYPAD) |
                        (1 << RETRO_DEVICE_ANALOG) |
                        (1 << RETRO_DEVICE_POINTER);
    return true;
  case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
    *(unsigned *)data = 1;
    return true;
  case RETRO_ENVIRONMENT_GET_LANGUAGE:
    *(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
    return true;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
    adopt((const retro_core_options_v2 *)data);
    return true;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
    adopt(data ? ((const retro_core_options_v2_intl *)data)->us : nullptr);
    return true;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
    adopt((const retro_core_option_definition *)data);
    return true;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
    adopt(data ? ((const retro_core_options_intl *)data)->us : nullptr);
    return true;
  case RETRO_ENVIRONMENT_SET_VARIABLES:
    adopt((const retro_variable *)data);
    return true;
  case RETRO_ENVIRONMENT_GET_VARIABLE: {
    auto variable = (retro_variable *)data;
    if (!variable || !variable->key)
      return false;
    auto found = options.find(variable->key);
    variable->value = found == options.end() ? nullptr : found->second.c_str();
    return variable->value != nullptr;
  }
  case RETRO_ENVIRONMENT_SET_MESSAGE: {
    auto message = (const retro_message *)data;
    if (message && message->msg) {
      logLine(RETRO_LOG_WARN, message->msg);
      std::lock_guard<std::mutex> guard(logLock);
      lastCoreMessage = message->msg;
    }
    return true;
  }
  case RETRO_ENVIRONMENT_GET_CURRENT_SOFTWARE_FRAMEBUFFER: {
    auto frame = (retro_framebuffer *)data;
    if (!frame->width || !frame->height ||
        size_t(frame->width) * frame->height > softwareFrame.size())
      return false;
    frame->data = softwareFrame.data();
    frame->pitch = size_t(frame->width) * 4;
    frame->format = RETRO_PIXEL_FORMAT_XRGB8888;
    frame->memory_flags = 0;
    return true;
  }
  case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
    auto info = (const retro_system_av_info *)data;
    if (info->timing.fps > 0)
      frameRate = info->timing.fps;
    if (info->timing.sample_rate > 0 &&
        info->timing.sample_rate != sampleRate.load())
      hostLog(RETRO_LOG_WARN,
              "Core changed its sample rate to %f after start. Audio keeps "
              "the original rate.",
              info->timing.sample_rate);
    return true;
  }
  case RETRO_ENVIRONMENT_SHUTDOWN:
    stopRequested = true;
    return true;
  // Vulkan only. melonDS DS asks for OpenGL and falls back to software
  // rendering when refused.
  case RETRO_ENVIRONMENT_SET_HW_RENDER: {
    auto render = (retro_hw_render_callback *)data;
    if (render->context_type != RETRO_HW_CONTEXT_VULKAN ||
        !vulkan::load(vulkanLibrary.empty() ? nullptr : vulkanLibrary.c_str()))
      return false;
    // OpenGL entry points. A Vulkan core has no use for them.
    render->get_current_framebuffer = []() -> uintptr_t { return 0; };
    render->get_proc_address = [](const char *) -> retro_proc_address_t {
      return nullptr;
    };
    hardware = *render;
    return true;
  }
  case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE:
    return vulkan::negotiate(
        (const retro_hw_render_context_negotiation_interface *)data);
  case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE:
    *(const retro_hw_render_interface **)data = vulkan::interface();
    return vulkan::interface() != nullptr;
  // Accepted and ignored. The frame passed to the video callback carries its
  // own size, and one joypad on one port needs no descriptors.
  case RETRO_ENVIRONMENT_SET_GEOMETRY:
  case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
  case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
  case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
  case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
  case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
  case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
  case RETRO_ENVIRONMENT_SET_MINIMUM_AUDIO_LATENCY:
    return true;
  // Everything else is unsupported, notably the extended message, VFS,
  // rumble, sensor and microphone interfaces.
  default:
    return false;
  }
}

uint32_t *screenPixels(int buffer, int screen) {
  return (uint32_t *)(videoMemory() +
                      (size_t(buffer) * FOLIO_MAX_SCREENS + screen) *
                          FOLIO_SCREEN_BYTES);
}

void RETRO_CALLCONV videoRefresh(const void *data, unsigned width,
                                 unsigned height, size_t pitch) {
  if (!data) // Duplicate of the previous frame.
    return;
  // Write into a buffer the renderer cannot be reading.
  int latest = videoLatest.load(), held0 = videoHeld0.load(),
      held1 = videoHeld1.load();
  while (videoBack == latest || videoBack == held0 || videoBack == held1)
    videoBack = (videoBack + 1) % FOLIO_VIDEO_BUFFERS;
  // A frame drawn with Vulkan is cut into screens on the GPU, at the size it
  // was drawn. A software frame is cut here.
  bool drawn = data == RETRO_HW_FRAME_BUFFER_VALID;
  if (width < unsigned(referenceWidth) || height < unsigned(referenceHeight) ||
      uint64_t(width) * referenceHeight != uint64_t(height) * referenceWidth ||
      (drawn ? !vulkan::present(videoBack, width, height, referenceWidth,
                                screens, screenCount)
             : pitch < size_t(width) * 4)) {
    if (!videoUnsupported.exchange(true))
      hostLog(RETRO_LOG_ERROR, "Unsupported frame %ux%u with pitch %zu", width,
              height, pitch);
    return;
  }
  if (drawn) {
    videoLatest.store(videoBack);
    return;
  }
  bool native = width == unsigned(referenceWidth);
  for (int s = 0; s < screenCount; s++) {
    const FolioRect &r = screens[s];
    uint32_t *out = screenPixels(videoBack, s);
    for (int y = 0; y < r.height; y++) {
      auto row = (const uint32_t *)((const uint8_t *)data +
                                    size_t(r.y + y) * height / referenceHeight *
                                        pitch);
      if (native)
        memcpy(out + size_t(y) * r.width, row + r.x, size_t(r.width) * 4);
      else
        for (int x = 0; x < r.width; x++)
          out[size_t(y) * r.width + x] =
              row[size_t(r.x + x) * width / referenceWidth];
    }
  }
  videoLatest.store(videoBack);
}

size_t RETRO_CALLCONV audioBatch(const int16_t *data, size_t count) {
  unsigned head = audioHead.load(),
           space = audioCapacity - (head - audioTail.load());
  // On overflow the newest samples are dropped. The reader bounds latency by
  // skipping ahead, so this only happens when nobody is reading.
  size_t n = std::min<size_t>(count, space);
  for (size_t i = 0; i < n; i++, head++) {
    audioRing[2 * (head % audioCapacity)] = data[2 * i];
    audioRing[2 * (head % audioCapacity) + 1] = data[2 * i + 1];
  }
  audioHead.store(head);
  return count;
}

void RETRO_CALLCONV audioSample(int16_t left, int16_t right) {
  int16_t pair[] = {left, right};
  audioBatch(pair, 1);
}

void RETRO_CALLCONV inputPoll() {}

// Maps a native pixel on the touch screen to the pointer range, which spans
// the whole core frame. Pixel centres are used so cores recover the exact
// pixel after scaling back.
int16_t pointerAxis(double pixel, int offset, int extent) {
  double half = extent / 2.0;
  return int16_t((offset + pixel + 0.5 - half) / half * 0x7fff);
}

int16_t RETRO_CALLCONV inputState(unsigned port, unsigned device,
                                  unsigned index, unsigned id) {
  if (port)
    return 0;
  switch (device) {
  case RETRO_DEVICE_JOYPAD: {
    uint32_t mask = buttons.load() & 0xffff;
    return id == RETRO_DEVICE_ID_JOYPAD_MASK ? int16_t(mask)
           : id < 16                         ? (mask >> id) & 1
                                             : 0;
  }
  case RETRO_DEVICE_ANALOG:
    if (index <= RETRO_DEVICE_INDEX_ANALOG_RIGHT && id <= 1)
      return int16_t(sticks[index * 2 + id].load());
    return 0;
  case RETRO_DEVICE_POINTER: {
    if (index || touchSampled < 0 || touchScreen < 0)
      return 0;
    const FolioRect &r = screens[touchScreen];
    switch (id) {
    case RETRO_DEVICE_ID_POINTER_X:
      return pointerAxis(int32_t(touchSampled >> 32), r.x, referenceWidth);
    case RETRO_DEVICE_ID_POINTER_Y:
      return pointerAxis(int32_t(touchSampled), r.y, referenceHeight);
    case RETRO_DEVICE_ID_POINTER_PRESSED:
    case RETRO_DEVICE_ID_POINTER_COUNT:
      return 1;
    }
    return 0;
  }
  }
  return 0;
}

bool writeAll(int fd, const uint8_t *data, size_t length) {
  while (length) {
    ssize_t n = write(fd, data, length);
    if (n < 0 && errno == EINTR)
      continue;
    if (n <= 0)
      return false;
    data += n;
    length -= size_t(n);
  }
  return true;
}

// Builds the message folioOpen returns, adding what the core itself said.
const char *fail(const char *message) {
  std::lock_guard<std::mutex> guard(logLock);
  failure = message;
  const std::string &detail =
      lastCoreMessage.empty() ? lastCoreError : lastCoreMessage;
  if (!detail.empty())
    failure += "\n\n" + detail;
  return failure.c_str();
}

void openLog(const char *path) {
  std::lock_guard<std::mutex> guard(logLock);
  if (logFile)
    fclose(logFile);
  logFile = path ? fopen(path, "a") : nullptr;
  lastCoreError.clear();
  lastCoreMessage.clear();
}

} // namespace

const char *folioOpen(const FolioConfig *config) {
  if (isOpen)
    return fail("A game is already running.");
  openLog(config->logPath);
  if (!videoMemory())
    return fail("Out of memory.");
  if (config->screenCount < 1 || config->screenCount > FOLIO_MAX_SCREENS ||
      config->referenceWidth <= 0 || config->referenceHeight <= 0)
    return fail("Invalid screen configuration.");
  for (int i = 0; i < config->screenCount; i++) {
    const FolioRect &r = config->screens[i];
    if (r.x < 0 || r.y < 0 || r.width <= 0 || r.height <= 0 ||
        r.x + r.width > config->referenceWidth ||
        r.y + r.height > config->referenceHeight ||
        size_t(r.width) * r.height * 4 > FOLIO_SCREEN_BYTES)
      return fail("Invalid screen configuration.");
  }

  void *&handle = loaded[config->corePath];
  if (!handle)
    handle = dlopen(config->corePath, RTLD_LOCAL | RTLD_NOW);
  if (!handle) {
    const char *reason = dlerror();
    std::string detail = reason ? reason : "";
    loaded.erase(config->corePath);
    hostLog(RETRO_LOG_WARN, "%s", detail.c_str());
    {
      // dlopen lists every path it tried. Keep the message readable.
      std::lock_guard<std::mutex> guard(logLock);
      lastCoreError = detail.substr(0, detail.find(": tried:"));
    }
    return fail("The core could not be loaded.");
  }
#define RESOLVE(name)                                                          \
  core.name = (decltype(core.name))dlsym(handle, "retro_" #name);              \
  if (!core.name)                                                              \
    return fail("This file is not a complete Libretro core.");
  RESOLVE(init)
  RESOLVE(deinit)
  RESOLVE(api_version)
  RESOLVE(get_system_info)
  RESOLVE(get_system_av_info)
  RESOLVE(set_environment)
  RESOLVE(set_video_refresh)
  RESOLVE(set_audio_sample)
  RESOLVE(set_audio_sample_batch)
  RESOLVE(set_input_poll)
  RESOLVE(set_input_state)
  RESOLVE(load_game)
  RESOLVE(unload_game)
  RESOLVE(run)
  RESOLVE(get_memory_data)
  RESOLVE(get_memory_size)
#undef RESOLVE

  retro_system_info info{};
  core.get_system_info(&info);
  if (core.api_version() != RETRO_API_VERSION || !info.library_name ||
      !strcasestr(info.library_name, config->nameMatch))
    return fail("This is not the expected Libretro core.");
  description = std::string(info.library_name) + " " +
                (info.library_version ? info.library_version : "");
  hostLog(RETRO_LOG_INFO, "Opening %s with %s", config->gamePath,
          description.c_str());

  systemDirectory = config->systemDirectory;
  saveDirectory = config->saveDirectory;
  vulkanLibrary = config->vulkanLibrary ? config->vulkanLibrary : "";
  hardware = {};
  options.clear();
  for (auto o = config->options; o && o[0] && o[1]; o += 2)
    options[o[0]] = o[1];
  referenceWidth = config->referenceWidth;
  referenceHeight = config->referenceHeight;
  screenCount = config->screenCount;
  touchScreen =
      config->touchScreen < config->screenCount ? config->touchScreen : -1;
  memcpy(screens, config->screens, sizeof screens);
  softwareFrame.assign(size_t(referenceWidth) * referenceHeight, 0);

  buttons = 0;
  for (auto &axis : sticks)
    axis = 0;
  touchNow = touchLatched = touchSampled = -1;
  videoLatest = videoHeld0 = videoHeld1 = -1;
  videoBack = 0;
  frameCount = 0;
  audioUnderruns = 0;
  audioHead = audioTail = 0;
  playback = {};
  stopRequested = videoUnsupported = false;
  framesSinceFlush = 0;
  save = {};
  memset(videoMemory(), 0,
         size_t(FOLIO_VIDEO_BUFFERS) * FOLIO_MAX_SCREENS * FOLIO_SCREEN_BYTES);

  core.set_environment(environment);
  core.set_video_refresh(videoRefresh);
  core.set_audio_sample(audioSample);
  core.set_audio_sample_batch(audioBatch);
  core.set_input_poll(inputPoll);
  core.set_input_state(inputState);

  // The game buffer only has to live until retro_load_game returns.
  std::vector<uint8_t> rom;
  retro_game_info game{config->gamePath, nullptr, 0, nullptr};
  if (!info.need_fullpath) {
    std::ifstream file(config->gamePath, std::ios::binary | std::ios::ate);
    auto size = file.tellg();
    if (size < 512 || size > (std::streamoff(1) << 30))
      return fail("The game file is missing, empty or too large.");
    rom.resize(size_t(size));
    if (!file.seekg(0).read((char *)rom.data(), size))
      return fail("The game file could not be read.");
    game.data = rom.data();
    game.size = rom.size();
  }
  core.init();
  if (!core.load_game(&game)) {
    core.deinit();
    return fail("The core could not load this game.");
  }
  isOpen = true;
  rom = {};

  if (hardware.context_reset) {
    // A core that renders with Vulkan loads the game inside context_reset,
    // and can only report a failure there as a message.
    {
      std::lock_guard<std::mutex> guard(logLock);
      lastCoreMessage.clear();
    }
    const char *problem = vulkan::start();
    if (!problem) {
      contextLive = true;
      try {
        hardware.context_reset();
      } catch (...) {
        problem = "The core could not start its Vulkan renderer.";
      }
    }
    bool refused;
    {
      std::lock_guard<std::mutex> guard(logLock);
      refused = !lastCoreMessage.empty();
    }
    if (problem || refused) {
      folioClose();
      return fail(problem ? problem : "The core could not load this game.");
    }
  }

  retro_system_av_info av{};
  core.get_system_av_info(&av);
  sampleRate = av.timing.sample_rate;
  frameRate = av.timing.fps;
  if (av.timing.sample_rate <= 0 || av.timing.fps <= 0) {
    folioClose();
    return fail("The core reported invalid timing.");
  }
  hostLog(RETRO_LOG_INFO, "%.3f fps, %.3f Hz, base %ux%u", av.timing.fps,
          av.timing.sample_rate, av.geometry.base_width,
          av.geometry.base_height);

  if (config->sramPath) {
    // Cores install the save buffer on the first retro_run, so it is filled
    // here, between load and run.
    save.managed = true;
    save.path = config->sramPath;
    size_t length = core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    auto data = (uint8_t *)core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    save.existed = lstat(save.path.c_str(), &save.original) == 0;
    if ((!save.existed && errno != ENOENT) || (length && !data)) {
      folioClose();
      return fail("The save file could not be inspected.");
    }
    if (save.existed) {
      if (!S_ISREG(save.original.st_mode) || !length ||
          size_t(save.original.st_size) != length) {
        folioClose();
        return fail(
            "The save file is not the size this game expects, so it was left "
            "untouched. Move it aside to start a new save.");
      }
      if (!std::ifstream(save.path, std::ios::binary)
               .read((char *)data, std::streamsize(length))) {
        folioClose();
        return fail("The save file could not be read.");
      }
    }
    if (length)
      save.written.assign(data, data + length);
  }
  return nullptr;
}

FolioStatus folioRunFrame() {
  touchSampled = touchLatched.exchange(-1);
  if (touchSampled < 0)
    touchSampled = touchNow.load();
  core.run();
  frameCount++;
  if (stopRequested)
    return FolioCoreStopped;
  if (videoUnsupported)
    return FolioVideoUnsupported;
  // About once a second.
  if (++framesSinceFlush >= 60) {
    framesSinceFlush = 0;
    if (!folioFlushSave())
      return FolioSaveFailed;
  }
  return FolioRunning;
}

bool folioFlushSave() {
  if (!isOpen || !save.managed)
    return true;
  // Queried every time: cores may reallocate the buffer.
  size_t length = core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
  auto data = (const uint8_t *)core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
  if (!length)
    return save.written.empty();
  if (!data || length != save.written.size())
    return false;
  if (!memcmp(data, save.written.data(), length))
    return true;
  // Refuse to replace a file that changed behind our back.
  struct stat now;
  if (lstat(save.path.c_str(), &now) == 0) {
    if (!save.existed || now.st_ino != save.original.st_ino ||
        size_t(now.st_size) != length ||
        now.st_mtimespec.tv_sec != save.original.st_mtimespec.tv_sec ||
        now.st_mtimespec.tv_nsec != save.original.st_mtimespec.tv_nsec)
      return false;
  } else if (save.existed || errno != ENOENT)
    return false;
  // Write a sibling file and rename it over the save, so a crash or a full
  // disk never leaves a partial save behind.
  std::string temporary = save.path + ".XXXXXX";
  int fd = mkstemp(temporary.data());
  if (fd < 0)
    return false;
  bool ok = writeAll(fd, data, length) &&
            fchmod(fd, save.existed ? save.original.st_mode & 0777 : 0644) ==
                0 &&
            fsync(fd) == 0;
  if (close(fd) || !ok || rename(temporary.c_str(), save.path.c_str())) {
    unlink(temporary.c_str());
    return false;
  }
  save.existed = true;
  if (lstat(save.path.c_str(), &save.original))
    return false;
  save.written.assign(data, data + length);
  return true;
}

void folioClose() {
  if (!isOpen)
    return;
  isOpen = false;
  core.unload_game();
  if (contextLive && hardware.context_destroy)
    hardware.context_destroy();
  contextLive = false;
  core.deinit();
  vulkan::stop();
  save = {};
  hostLog(RETRO_LOG_INFO, "Closed after %llu frames",
          (unsigned long long)frameCount.load());
  std::lock_guard<std::mutex> guard(logLock);
  if (logFile)
    fclose(logFile);
  logFile = nullptr;
}

const char *folioCoreDescription() { return description.c_str(); }
double folioFrameRate() { return frameRate.load(); }
double folioSampleRate() { return sampleRate.load(); }
uint64_t folioFrameCount() { return frameCount.load(); }
uint64_t folioAudioUnderruns() { return audioUnderruns.load(); }

void folioSetButtons(uint32_t mask) { buttons.store(mask); }

void folioSetSticks(int32_t leftX, int32_t leftY, int32_t rightX,
                    int32_t rightY) {
  int32_t values[] = {leftX, leftY, rightX, rightY};
  for (int i = 0; i < 4; i++)
    sticks[i].store(std::clamp(values[i], -0x7fff, 0x7fff));
}

void folioSetTouch(int32_t x, int32_t y) {
  int64_t packed = x < 0 || y < 0 ? -1 : int64_t(x) << 32 | uint32_t(y);
  touchNow.store(packed);
  if (packed >= 0)
    touchLatched.store(packed);
}

void *folioVideoStorage(int32_t buffer, int32_t screen) {
  if (buffer < 0 || buffer >= FOLIO_VIDEO_BUFFERS || screen < 0 ||
      screen >= FOLIO_MAX_SCREENS || !videoMemory())
    return nullptr;
  return screenPixels(buffer, screen);
}

void *folioVideoTexture(int32_t buffer, int32_t screen) {
  if (buffer < 0 || buffer >= FOLIO_VIDEO_BUFFERS || screen < 0 ||
      screen >= FOLIO_MAX_SCREENS)
    return nullptr;
  return vulkan::texture(buffer, screen);
}

int32_t folioVideoAcquire() {
  int previous = videoHeld0.load();
  for (;;) {
    int latest = videoLatest.load();
    if (latest < 0 || latest == previous)
      return latest;
    videoHeld1.store(previous);
    videoHeld0.store(latest);
    // The writer never writes to the latest buffer. If it published a newer
    // one in between, take that instead.
    if (videoLatest.load() == latest)
      return latest;
  }
}

int32_t folioAudioRead(float *left, float *right, int32_t count) {
  constexpr double targetSeconds = 0.045, maxStretch = 0.005;
  unsigned tail = audioTail.load(), available = audioHead.load() - tail;
  double target = sampleRate.load() * targetSeconds;
  int filled = 0;
  if (!playback.primed && available >= target) {
    playback.primed = true;
    playback.position = 0;
    playback.level = available;
  }
  if (playback.primed) {
    // Bound latency after a stall by dropping the oldest audio.
    if (available > target * 3) {
      unsigned skip = available - unsigned(target);
      tail += skip;
      available -= skip;
      playback.level = available;
    }
    // Consume slightly faster or slower than real time to hold the buffer at
    // its target, absorbing the difference between the emulation clock and
    // the audio hardware clock.
    playback.level += (available - playback.level) * 0.02;
    double error = std::clamp((playback.level - target) / target, -1.0, 1.0);
    double step = 1 + error * maxStretch;
    for (; filled < count; filled++) {
      unsigned index = unsigned(playback.position);
      if (index + 1 >= available)
        break;
      float t = float(playback.position - index);
      const int16_t *a = &audioRing[2 * ((tail + index) % audioCapacity)];
      const int16_t *b = &audioRing[2 * ((tail + index + 1) % audioCapacity)];
      left[filled] = (a[0] + (b[0] - a[0]) * t) / 32768.f;
      right[filled] = (a[1] + (b[1] - a[1]) * t) / 32768.f;
      playback.position += step;
    }
    unsigned used = std::min(unsigned(playback.position), available);
    playback.position -= used;
    audioTail.store(tail + used);
    if (filled < count) {
      playback.primed = false;
      audioUnderruns++;
    }
  }
  for (int i = filled; i < count; i++)
    left[i] = right[i] = 0;
  return filled;
}
