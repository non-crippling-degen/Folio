// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
const char *coreOpen(const char *rom, const char *core, const char *folder,
                     const char *save, bool azahar);
bool coreFrame(void);
bool coreFlush(void);
void coreClose(void);
double coreRate(void);
uint64_t coreFrames(void);
bool coreAudible(void);
double coreFPS(void);
void coreTouch(int x, int y);
void coreKeys(uint32_t mask);
void sticks(int x, int y, int z, int w);
void corePixels(void *dst, int screen);
int coreAudio(float *left, float *right, int count);
#ifdef __cplusplus
}
#endif
