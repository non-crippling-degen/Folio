// SPDX-License-Identifier: GPL-3.0-or-later
//
// A deterministic Libretro core used to test the host without an emulator.
// It draws two stacked 256x192 screens and encodes the input it saw into
// known pixels.
//   top (0,0): joypad bitmask         top (1,0): left stick x & 0xffff
//   bottom (0,0): 0x80000000 | touchX << 12 | touchY, or 0 when not pressed
//   elsewhere: 0xff000000 | frame << 16 | y << 8 | x
// Holding A increments save byte 1 once a frame. A game whose first byte is
// 'F' fails to load.
#include "libretro.h"
#include <stdlib.h>
#include <string.h>

enum { W = 256, H = 384, SAVE = 64 };
static retro_environment_t environment;
static retro_video_refresh_t video;
static retro_audio_sample_batch_t audio;
static retro_input_state_t input;
static uint32_t *pixels;
static uint8_t sram[SAVE];
static unsigned frame, scale = 1;
static int16_t wave;

unsigned retro_api_version(void) { return RETRO_API_VERSION; }
void retro_set_environment(retro_environment_t cb) { environment = cb; }
void retro_set_video_refresh(retro_video_refresh_t cb) { video = cb; }
void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { audio = cb; }
void retro_set_input_poll(retro_input_poll_t cb) { (void)cb; }
void retro_set_input_state(retro_input_state_t cb) { input = cb; }
void retro_init(void) {}
void retro_deinit(void) {}
void retro_reset(void) {}
void retro_set_controller_port_device(unsigned port, unsigned device) {
  (void)port;
  (void)device;
}
void retro_get_system_info(struct retro_system_info *info) {
  memset(info, 0, sizeof *info);
  info->library_name = "Folio Stub";
  info->library_version = "1";
  info->valid_extensions = "stub";
}
void retro_get_system_av_info(struct retro_system_av_info *info) {
  memset(info, 0, sizeof *info);
  info->geometry.base_width = W;
  info->geometry.base_height = H;
  info->geometry.max_width = W * 2;
  info->geometry.max_height = H * 2;
  info->timing.fps = 60;
  info->timing.sample_rate = 32000;
}
bool retro_load_game(const struct retro_game_info *game) {
  enum retro_pixel_format format = RETRO_PIXEL_FORMAT_XRGB8888;
  if (!environment(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &format))
    return false;
  if (game && game->size && ((const char *)game->data)[0] == 'F') {
    struct retro_message message = {"The stub refuses this game.", 60};
    environment(RETRO_ENVIRONMENT_SET_MESSAGE, &message);
    return false;
  }
  struct retro_variable variable = {"stub_scale", NULL};
  scale = environment(RETRO_ENVIRONMENT_GET_VARIABLE, &variable) &&
                  variable.value && variable.value[0] == '2'
              ? 2
              : 1;
  pixels = malloc(sizeof(uint32_t) * W * H * 4);
  memset(sram, 0, sizeof sram);
  frame = 0;
  wave = 0;
  return true;
}
void retro_unload_game(void) {
  free(pixels);
  pixels = NULL;
}
static uint32_t pixel(unsigned x, unsigned y, uint32_t mask, uint32_t stick,
                      uint32_t touch) {
  if (x == 0 && y == 0)
    return mask;
  if (x == 1 && y == 0)
    return stick;
  if (x == 0 && y == H / 2)
    return touch;
  return 0xff000000u | (frame & 0xff) << 16 | (y & 0xff) << 8 | (x & 0xff);
}
void retro_run(void) {
  uint32_t mask =
      (uint16_t)input(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_MASK);
  uint32_t stick = (uint16_t)input(0, RETRO_DEVICE_ANALOG, 0, 0);
  uint32_t touch = 0;
  if (input(0, RETRO_DEVICE_POINTER, 0, RETRO_DEVICE_ID_POINTER_PRESSED)) {
    int px = input(0, RETRO_DEVICE_POINTER, 0, RETRO_DEVICE_ID_POINTER_X);
    int py = input(0, RETRO_DEVICE_POINTER, 0, RETRO_DEVICE_ID_POINTER_Y);
    int x = (px + 0x7fff) * W / (0x7fff * 2);
    int y = (py + 0x7fff) * H / (0x7fff * 2) - H / 2;
    touch = 0x80000000u | (uint32_t)x << 12 | (uint32_t)y;
  }
  if (mask & 1 << RETRO_DEVICE_ID_JOYPAD_A)
    sram[1]++;
  unsigned w = W * scale, h = H * scale;
  for (unsigned y = 0; y < h; y++)
    for (unsigned x = 0; x < w; x++)
      pixels[y * w + x] = pixel(x / scale, y / scale, mask, stick, touch);
  video(pixels, w, h, w * 4);
  int16_t samples[533 * 2];
  for (int i = 0; i < 533; i++, wave++) {
    samples[2 * i] = wave;
    samples[2 * i + 1] = (int16_t)-wave;
  }
  audio(samples, 533);
  frame++;
}
void *retro_get_memory_data(unsigned id) {
  return id == RETRO_MEMORY_SAVE_RAM ? sram : NULL;
}
size_t retro_get_memory_size(unsigned id) {
  return id == RETRO_MEMORY_SAVE_RAM ? SAVE : 0;
}
size_t retro_serialize_size(void) { return 0; }
bool retro_serialize(void *data, size_t size) {
  (void)data;
  (void)size;
  return false;
}
bool retro_unserialize(const void *data, size_t size) {
  (void)data;
  (void)size;
  return false;
}
void retro_cheat_reset(void) {}
void retro_cheat_set(unsigned index, bool enabled, const char *code) {
  (void)index;
  (void)enabled;
  (void)code;
}
bool retro_load_game_special(unsigned type, const struct retro_game_info *info,
                             size_t count) {
  (void)type;
  (void)info;
  (void)count;
  return false;
}
unsigned retro_get_region(void) { return RETRO_REGION_NTSC; }
