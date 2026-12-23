// SPDX-License-Identifier: GPL-3.0-or-later
#include "FolioCore.h"
#include "vendor/libretro.h"
#include <atomic>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <fstream>
#include <map>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>
using namespace std;
static mutex video;
static atomic_uint keys, head, tail;
static atomic_int touch{-1}, pending{-1};
static int sampled = -1;
static atomic_uint64_t frames{0};
static atomic_bool audible{false};
uint64_t coreFrames() { return frames.load(); }
bool coreAudible() { return audible.load(); }
static constexpr unsigned capacity = 8192;
static int16_t samples[capacity * 2];
namespace host {
static bool three;
static vector<uint8_t> rom, previous;
static map<string, string> options;
static string path;
static bool existed;
static struct stat original;
static double fps;
static decltype(&retro_get_memory_data) memory;
static decltype(&retro_get_memory_size) length;
static void logger(enum retro_log_level level, const char *fmt, ...) {
  if (level < RETRO_LOG_WARN)
    return;
  va_list a;
  va_start(a, fmt);
  vfprintf(stderr, fmt, a);
  va_end(a);
}
static void defaults(retro_core_options_v2 *optionsV2) {
  if (!optionsV2)
    return;
  for (auto p = optionsV2->definitions; p && p->key; p++) {
    auto value = p->default_value ? p->default_value : p->values[0].value;
    if (value)
      options.emplace(p->key, value);
  }
}
static void *handles[2];
static string root, game;
static uint32_t frame[2][400 * 240];
static atomic_bool quit;
static atomic_int ax, ay, bx, by;
static double rate;
static decltype(&retro_run) run;
static decltype(&retro_unload_game) unload;
static decltype(&retro_deinit) deinit;
static bool env(unsigned cmd, void *d) {
  switch (cmd) {
  case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
  case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
    *(const char **)d = root.c_str();
    return true;
  case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
    return *(retro_pixel_format *)d == RETRO_PIXEL_FORMAT_XRGB8888;
  case RETRO_ENVIRONMENT_GET_CAN_DUPE:
  case RETRO_ENVIRONMENT_GET_JIT_CAPABLE:
    *(bool *)d = true;
    return true;
  case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
    *(bool *)d = false;
    return true;
  case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
    *(unsigned *)d = 2;
    return true;
  case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
    ((retro_log_callback *)d)->log = logger;
    return true;
  case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
    return true;
  case RETRO_ENVIRONMENT_GET_LANGUAGE:
    *(unsigned *)d = RETRO_LANGUAGE_ENGLISH;
    return true;
  case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
    *(unsigned *)d = 1;
    return true;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
    defaults((retro_core_options_v2 *)d);
    return true;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
    defaults(((retro_core_options_v2_intl *)d)->us);
    return true;
  case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
  case RETRO_ENVIRONMENT_SET_GEOMETRY:
    return true;
  case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
    rate = ((retro_system_av_info *)d)->timing.sample_rate;
    return true;
  case RETRO_ENVIRONMENT_SHUTDOWN:
    quit = true;
    return true;
  case RETRO_ENVIRONMENT_GET_VARIABLE: {
    auto v = (retro_variable *)d;
    string k = v->key;
    if (k == "citra_graphics_api")
      v->value = "Software";
    else if (k == "citra_layout_option")
      v->value = "default";
    else if (k == "citra_resolution_factor")
      v->value = "1";
    else if (k == "citra_enable_touch_touchscreen" || k == "citra_use_cpu_jit")
      v->value = "enabled";
    else if (k == "citra_frontend_layout" ||
             k == "citra_enable_mouse_touchscreen")
      v->value = "disabled";
    else {
      if (options.count(k)) {
        v->value = options.at(k).c_str();
        return true;
      }
      v->value = nullptr;
      return false;
    }
    return true;
  }
  default:
    return false;
  }
}
static void present(const void *data, unsigned w, unsigned h, size_t pitch) {
  if (!data)
    return;
  if (!three && data != RETRO_HW_FRAME_BUFFER_VALID && w == 256 && h == 384 &&
      pitch >= 1024) {
    lock_guard l(video);
    for (int y = 0; y < 384; y++)
      memcpy(frame[y / 192] + (y % 192) * 256, (const char *)data + y * pitch,
             1024);
    return;
  }
  if (!three || data == RETRO_HW_FRAME_BUFFER_VALID || w < 400 || h < 480 ||
      pitch < w * 4 || w * 480 != h * 400) {
    quit = true;
    return;
  }
  lock_guard l(video);
  for (int i = 0; i < 2; i++) {
    unsigned width = i ? 320 : 400;
    for (unsigned y = 0; y < 240; y++) {
      auto row = (const uint32_t *)((const char *)data +
                                    ((y + i * 240) * h / 480) * pitch);
      for (unsigned x = 0; x < width; x++)
        frame[i][y * width + x] =
            row[(x + (i ? 40 : 0)) * w / 400] | 0xff000000;
    }
  }
}
static size_t sound(const int16_t *b, size_t n) {
  unsigned h = head.load(), space = capacity - (h - tail.load());
  for (size_t i = 0; i < n && i < space; i++, h++) {
    samples[2 * (h % capacity)] = b[2 * i];
    samples[2 * (h % capacity) + 1] = b[2 * i + 1];
  }
  head = h;
  return n;
}
static int16_t input(unsigned port, unsigned device, unsigned idx,
                     unsigned id) {
  if (port)
    return 0;
  if (device == RETRO_DEVICE_JOYPAD) {
    constexpr int order[] = {1, 11, 2, 3, 6, 7, 5, 4, 0, 10, 9, 8, 12, 13};
    int mask = 0;
    auto k = keys.load();
    for (int i = 0; i < 14; i++)
      mask |= ((k >> order[i]) & 1) << i;
    return id == RETRO_DEVICE_ID_JOYPAD_MASK ? mask
           : id < 14                         ? (mask >> id) & 1
                                             : 0;
  }
  if (device == RETRO_DEVICE_ANALOG)
    return idx ? (id ? by.load() : bx.load()) : (id ? ay.load() : ax.load());
  if (device == RETRO_DEVICE_POINTER && idx == 0) {
    int p = sampled;
    if (p < 0)
      return 0;
    if (id == RETRO_DEVICE_ID_POINTER_PRESSED ||
        id == RETRO_DEVICE_ID_POINTER_COUNT)
      return 1;
    if (!three) {
      if (id == 0)
        return (p % 256) * 65534 / 255 - 32767;
      if (id == 1)
        return (p / 256 + 192) * 65534 / 383 - 32767;
    }
    if (id == 0)
      return (p % 320 + 40) * 65534 / 399 - 32767;
    if (id == 1)
      return (p / 320 + 240) * 65534 / 479 - 32767;
  }
  return 0;
}
} // namespace host
using namespace host;
void sticks(int x, int y, int z, int w) {
  ax = x;
  ay = y;
  bx = z;
  by = w;
}
void coreKeys(uint32_t k) { keys = k; }
void coreTouch(int x, int y) {
  int p = x < 0 ? -1 : y * (three ? 320 : 256) + x;
  touch = p;
  if (p >= 0)
    pending = p;
}
void corePixels(void *d, int i) {
  lock_guard l(video);
  memcpy(d, frame[i], three ? (i ? 320 : 400) * 240 * 4 : 256 * 192 * 4);
}
double coreRate() { return rate; }
double coreFPS() { return fps; }
void coreClose() {
  unload();
  deinit();
  rom.clear();
  rom.shrink_to_fit();
  previous.clear();
}
bool coreFlush() {
  if (three)
    return true;
  auto len = length(RETRO_MEMORY_SAVE_RAM);
  auto data = (uint8_t *)memory(RETRO_MEMORY_SAVE_RAM);
  if (!len)
    return previous.empty();
  if (!data || len != previous.size())
    return false;
  if (!memcmp(data, previous.data(), len))
    return true;
  struct stat st;
  if (lstat(path.c_str(), &st) == 0) {
    if (!existed || st.st_ino != original.st_ino || st.st_size != len ||
        st.st_mtimespec.tv_sec != original.st_mtimespec.tv_sec ||
        st.st_mtimespec.tv_nsec != original.st_mtimespec.tv_nsec)
      return false;
  } else if (existed || errno != ENOENT)
    return false;
  string tmp = path + ".XXXXXX";
  int fd = mkstemp(tmp.data());
  if (fd < 0)
    return false;
  bool ok = write(fd, data, len) == len && fsync(fd) == 0;
  if (close(fd) || !ok || rename(tmp.c_str(), path.c_str())) {
    unlink(tmp.c_str());
    return false;
  }
  existed = true;
  if (lstat(path.c_str(), &original))
    return false;

  previous.assign(data, data + len);
  return true;
}
static unsigned ticks;
bool coreFrame() {
  sampled = pending.exchange(-1);
  if (sampled < 0)
    sampled = touch.load();
  run();
  frames++;
  return !quit && (++ticks % 60 != 0 || coreFlush());
}
int coreAudio(float *l, float *r, int n) {
  unsigned t = tail.load(), avail = head.load() - t;
  for (int i = 0; i < n; i++) {
    if (i < avail) {
      l[i] = samples[2 * (t % capacity)] / 32768.f;
      r[i] = samples[2 * (t % capacity) + 1] / 32768.f;
      t++;
    } else
      l[i] = r[i] = 0;
  }
  if (!audible)
    for (int i = 0; i < n; i++)
      if (l[i] || r[i]) {
        audible = true;
        break;
      }
  tail = t;
  return min(unsigned(n), avail);
}
const char *coreOpen(const char *file, const char *core, const char *folder,
                     const char *save, bool azahar) {
  three = azahar;
  auto &handle = handles[three];
  if (!handle)
    handle = dlopen(core, RTLD_LOCAL | RTLD_NOW);
  if (!handle)
    return dlerror();
#define SYM(n)                                                                 \
  auto n = (decltype(&retro_##n))dlsym(handle, "retro_" #n);                   \
  if (!n)                                                                      \
  return "Incomplete Libretro core."
  SYM(init);
  SYM(set_environment);
  SYM(set_video_refresh);
  SYM(set_audio_sample_batch);
  SYM(set_audio_sample);
  SYM(set_input_poll);
  SYM(set_input_state);
  SYM(load_game);
  SYM(get_system_av_info);
  SYM(get_system_info);
  SYM(api_version);
  SYM(run);
  SYM(unload_game);
  SYM(deinit);
  SYM(get_memory_data);
  SYM(get_memory_size);
#undef SYM
  host::run = run;
  unload = unload_game;
  host::deinit = deinit;
  memory = get_memory_data;
  length = get_memory_size;
  root = folder;
  game = file;
  path = save;
  quit = false;
  keys = 0;
  touch = -1;
  head = 0;
  tail = 0;
  rate = 0;
  ticks = 0;
  frames = 0;
  audible = false;
  pending = -1;
  sampled = -1;
  memset(frame, 0, sizeof(frame));
  options = {{"melonds_screen_layout1", "top-bottom"},
             {"melonds_number_of_screen_layouts", "1"},
             {"melonds_screen_gap", "0"},
             {"melonds_jit_enable", "enabled"},
             {"melonds_render_mode", "software"},
             {"melonds_touch_mode", "touch"},
             {"melonds_boot_mode", "direct"},
             {"melonds_sysfile_mode", "builtin"},
             {"melonds_homebrew_sdcard", "disabled"},
             {"melonds_network_mode", "disabled"},
             {"melonds_show_cursor", "disabled"},
             {"melonds_show_bios_warnings", "disabled"}};
  set_environment(env);
  set_video_refresh(present);
  set_audio_sample_batch(sound);
  set_audio_sample([](int16_t a, int16_t b) {
    int16_t pair[] = {a, b};
    sound(pair, 1);
  });
  set_input_poll([] {});
  set_input_state(input);
  retro_system_info info{};
  get_system_info(&info);
  if (api_version() != 1 || !info.library_name ||
      !strcasestr(info.library_name, three ? "azahar" : "melonds"))
    return "Wrong Libretro core.";
  fprintf(stderr, "%s %s fullpath %d\n", info.library_name,
          info.library_version, info.need_fullpath);
  retro_game_info g{game.c_str(), nullptr, 0, nullptr};
  if (!info.need_fullpath) {
    ifstream f(file, ios::binary | ios::ate);
    auto n = f.tellg();
    if (n < 4096 || n > 536870912)
      return "Invalid or unreadable game.";
    rom.resize(n);
    if (!f.seekg(0).read((char *)rom.data(), n))
      return "Cannot read game.";
    g.data = rom.data();
    g.size = rom.size();
  }
  init();
  if (!load_game(&g)) {
    deinit();
    return three ? "Azahar could not load this image. Use a supported "
                   "decrypted game."
                 : "melonDS DS could not load this image.";
  }
  retro_system_av_info av{};
  get_system_av_info(&av);
  rate = av.timing.sample_rate;
  fps = av.timing.fps;
  if (rate <= 0 || fps <= 0) {
    coreClose();
    return "Invalid core timing.";
  }
  if (!three) {
    auto len = length(RETRO_MEMORY_SAVE_RAM);
    auto data = (uint8_t *)memory(RETRO_MEMORY_SAVE_RAM);
    fprintf(stderr, "RAM %zu, rate %f fps %f\n", len, rate, fps);
    existed = lstat(save, &original) == 0;
    if ((!existed && errno != ENOENT) || (len && !data)) {
      coreClose();
      return "Cannot inspect save memory.";
    }
    if (existed) {
      if (!S_ISREG(original.st_mode) || original.st_size != len || !len) {
        coreClose();
        return "Save size differs from the core capacity. Original file left "
               "intact.";
      }
      if (!ifstream(save, ios::binary).read((char *)data, len)) {
        coreClose();
        return "Cannot read save.";
      }
    }
    if (len)
      previous.assign(data, data + len);
  }
  return nullptr;
}
