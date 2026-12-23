// SPDX-License-Identifier: GPL-3.0-or-later
#include "FolioCore.h"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <set>
int main(int argc, char **argv) {
  if (argc < 3)
    return 1;
  if (auto e =
          coreOpen(argv[1], getenv("CORE"), getenv("SYSTEM"), argv[2], false)) {
    puts(e);
    return 2;
  }
  auto start = std::chrono::steady_clock::now();
  int frames = argc > 3 ? atoi(argv[3]) : 600;
  float l[2048], r[2048], peak = 0;
  int audio = 0;
  unsigned px[49152];
  for (int i = 0; i < frames; i++) {
    coreKeys(i % 60 < 10 ? 1 : 0);
    if (!coreFrame())
      return 3;
    int n = coreAudio(l, r, 2048);
    audio += n;
    for (int j = 0; j < n; j++)
      peak = std::max(peak, fabsf(l[j]));
    if (i % 120 == 119) {
      corePixels(px, 0);
      printf("%d: %zu colors %08x\n", i + 1,
             std::set<unsigned>(px, px + 49152).size(), px[7925]);
    }
  }
  printf("%.1f fps, %d audio samples, peak %.3f\n",
         frames / std::chrono::duration<double>(
                      std::chrono::steady_clock::now() - start)
                      .count(),
         audio, peak);
  bool ok = coreFlush();
  coreClose();
  return ok ? 0 : 4;
}
