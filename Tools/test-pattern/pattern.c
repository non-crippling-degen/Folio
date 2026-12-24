// SPDX-License-Identifier: GPL-3.0-or-later
//
// A 3DS homebrew that draws a fixed test picture, for checking how a frontend
// shows the two screens and where it thinks the stylus is. It needs no SDK:
// it is one freestanding function that writes straight into the framebuffers
// the console boots with and reads the touch screen from the HID service.
//
// Both screens: a white outline one pixel wide on the outermost pixels, an
// 8 x 8 square two pixels in from each corner (red top left, green top
// right, blue bottom left, yellow bottom right) and a 32 x 32 checkerboard of
// single pixels in the middle. The top screen fades black to red from left
// to right and to green from top to bottom, with a cyan square crossing it
// one pixel a frame. The bottom screen fades to green and blue instead, and
// shows a magenta square with a black centre where it is touched. The square
// turns orange when the stylus lifts and stays until the next touch.
//
// Five small squares at the top left of the top screen report the steps of
// reaching the HID service: green for done, red for failed.
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;

#define INLINE static inline __attribute__((always_inline))

// The framebuffers a 3DS starts with, in VRAM: 240 pixels wide and one
// screen width tall, three bytes a pixel in the order blue, green, red. The
// screens are mounted sideways, so a row of the framebuffer is a column of
// the picture, bottom to top.
#define TOP ((u8 *)0x1F1E6000)
#define BOTTOM ((u8 *)0x1F48F000)
// Where the HID service's shared memory is mapped.
#define HID ((u8 *)0x10002000)

INLINE void put(u8 *screen, int x, int y, u32 rgb) {
  u8 *p = screen + (x * 240 + 239 - y) * 3;
  p[0] = rgb;
  p[1] = rgb >> 8;
  p[2] = rgb >> 16;
}

INLINE u32 picture(int top, int width, int x, int y) {
  if (x == 0 || y == 0 || x == width - 1 || y == 239)
    return 0xffffff;
  int left = x >= 2 && x < 10, right = x >= width - 10 && x < width - 2;
  int up = y >= 2 && y < 10, down = y >= 230 && y < 238;
  if (left && up)
    return 0xff0000;
  if (right && up)
    return 0x00ff00;
  if (left && down)
    return 0x0000ff;
  if (right && down)
    return 0xffff00;
  int x0 = width / 2 - 16;
  if (x >= x0 && x < x0 + 32 && y >= 104 && y < 136)
    return (x ^ y) & 1 ? 0xffffff : 0;
  if (top)
    return (x * 163 >> 8) << 16 | (y * 273 >> 8) << 8;
  return (x * 204 >> 8) << 8 | y * 273 >> 8;
}

INLINE void square(u8 *screen, int top, int width, int x0, int y0, int size,
                   u32 rgb, int restore) {
  for (int x = x0; x < x0 + size; x++)
    for (int y = y0; y < y0 + size; y++)
      if (x >= 0 && x < width && y >= 0 && y < 240)
        put(screen, x, y, restore ? picture(top, width, x, y) : rgb);
}

INLINE u32 *command(void) {
  u32 tls;
  __asm__ volatile("mrc p15, 0, %0, c13, c0, 3" : "=r"(tls));
  return (u32 *)(tls + 0x80);
}

INLINE u32 connectToPort(u32 *handle, const char *name) {
  register u32 r0 __asm__("r0") = 0;
  register u32 r1 __asm__("r1") = (u32)name;
  __asm__ volatile("svc 0x2d" : "+r"(r0), "+r"(r1) : : "r2", "r3", "r12", "memory");
  *handle = r1;
  return r0;
}

INLINE u32 sendSyncRequest(u32 handle) {
  register u32 r0 __asm__("r0") = handle;
  __asm__ volatile("svc 0x32" : "+r"(r0) : : "r1", "r2", "r3", "r12", "memory");
  return r0;
}

INLINE u32 mapMemoryBlock(u32 handle, u32 address, u32 mine, u32 others) {
  register u32 r0 __asm__("r0") = handle;
  register u32 r1 __asm__("r1") = address;
  register u32 r2 __asm__("r2") = mine;
  register u32 r3 __asm__("r3") = others;
  __asm__ volatile("svc 0x1f" : "+r"(r0) : "r"(r1), "r"(r2), "r"(r3) : "r12", "memory");
  return r0;
}

INLINE void sleepThread(u32 nanoseconds) {
  register u32 r0 __asm__("r0") = nanoseconds;
  register u32 r1 __asm__("r1") = 0;
  __asm__ volatile("svc 0x0a" : "+r"(r0), "+r"(r1) : : "r2", "r3", "r12", "memory");
}

// Maps the HID shared memory. Returns how many of the five steps worked.
INLINE int openTouch(void) {
  // Written word by word so that the name sits on the stack and the code
  // refers to nothing outside itself.
  volatile u32 port[2];
  port[0] = 0x3a767273; // "srv:"
  port[1] = 0;
  u32 *cmd = command(), srv, hid;
  if (connectToPort(&srv, (const char *)port))
    return 0;
  cmd[0] = 0x00010002; // srv:RegisterClient
  cmd[1] = 0x20;
  if (sendSyncRequest(srv) || cmd[1])
    return 1;
  cmd[0] = 0x00050100; // srv:GetServiceHandle
  cmd[1] = 0x3a646968; // "hid:USER"
  cmd[2] = 0x52455355;
  cmd[3] = 8;
  cmd[4] = 0;
  if (sendSyncRequest(srv) || cmd[1])
    return 2;
  hid = cmd[3];
  cmd[0] = 0x000a0000; // hid:GetIPCHandles
  if (sendSyncRequest(hid) || cmd[1])
    return 3;
  // Readable by this process, whatever the service keeps for itself.
  if (mapMemoryBlock(cmd[3], (u32)HID, 1, 0x10000000))
    return 4;
  return 5;
}

void _start(void) {
  for (int x = 0; x < 400; x++)
    for (int y = 0; y < 240; y++)
      put(TOP, x, y, picture(1, 400, x, y));
  for (int x = 0; x < 320; x++)
    for (int y = 0; y < 240; y++)
      put(BOTTOM, x, y, picture(0, 320, x, y));
  int steps = openTouch();
  for (int i = 0; i < 5; i++)
    square(TOP, 1, 400, 16 + i * 6, 3, 4, i < steps ? 0x00ff00 : 0xff0000, 0);

  int mover = 12, touchX = -1, touchY = -1, held = 0;
  for (;;) {
    square(TOP, 1, 400, mover, 40, 8, 0, 1);
    mover = mover >= 380 ? 12 : mover + 1;
    square(TOP, 1, 400, mover, 40, 8, 0x00ffff, 0);
    if (steps == 5) {
      // The newest of the eight touch samples the service keeps.
      const u8 *sample = HID + 0xc8 + *(const u32 *)(HID + 0xb8) % 8 * 8;
      int pressed = *(const u32 *)(sample + 4) & 1;
      int x = pressed ? *(const u16 *)sample : touchX;
      int y = pressed ? *(const u16 *)(sample + 2) : touchY;
      if (x != touchX || y != touchY || pressed != held) {
        if (touchX >= 0)
          square(BOTTOM, 0, 320, touchX - 4, touchY - 4, 9, 0, 1);
        square(BOTTOM, 0, 320, x - 4, y - 4, 9, pressed ? 0xff00ff : 0xff8000, 0);
        put(BOTTOM, x, y, 0);
        touchX = x;
        touchY = y;
        held = pressed;
      }
    }
    sleepThread(16000000);
  }
}
