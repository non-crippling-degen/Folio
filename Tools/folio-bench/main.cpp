// SPDX-License-Identifier: GPL-3.0-or-later
//
// Headless benchmark and smoke test for the Libretro host.
//
//   folio-bench run <core.dylib> <ds|3ds> <game> [frames]
//       Runs the game unthrottled and reports emulation speed and frame time
//       percentiles. Saves are never loaded or written: the core gets a
//       throwaway directory.
//   folio-bench timers
//       Compares how late two ways of sleeping until a frame deadline wake up.
#include "FolioCore.h"
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

using Clock = std::chrono::steady_clock;

static void report(const char *label, std::vector<double> &microseconds) {
  std::sort(microseconds.begin(), microseconds.end());
  double sum = 0;
  for (double v : microseconds)
    sum += v;
  auto at = [&](double q) {
    return microseconds[size_t(q * (microseconds.size() - 1))];
  };
  printf("%-28s mean %8.1f  p50 %8.1f  p99 %8.1f  max %8.1f  (µs)\n", label,
         sum / microseconds.size(), at(.5), at(.99), microseconds.back());
}

static int timers() {
  mach_timebase_info_data_t base;
  mach_timebase_info(&base);
  const double frame = 1e9 / 59.8261;
  auto ticks = [&](double ns) { return uint64_t(ns * base.denom / base.numer); };
  auto ns = [&](uint64_t t) { return double(t) * base.numer / base.denom; };
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  // Each strategy sleeps to 600 consecutive frame deadlines while a worker
  // pretends to emulate for 2 ms of every frame.
  auto measure = [&](const char *label, auto sleepUntil) {
    std::vector<double> late;
    uint64_t deadline = mach_absolute_time();
    for (int i = 0; i < 600; i++) {
      uint64_t busy = mach_absolute_time() + ticks(2e6);
      while (mach_absolute_time() < busy) {
      }
      deadline += ticks(frame);
      sleepUntil(deadline);
      late.push_back(ns(mach_absolute_time() - deadline) / 1e3);
    }
    report(label, late);
  };
  puts("Wake-up lateness over 600 frame deadlines:");
  measure("relative sleep", [&](uint64_t deadline) {
    uint64_t now = mach_absolute_time();
    if (deadline > now)
      std::this_thread::sleep_for(
          std::chrono::nanoseconds(int64_t(ns(deadline - now))));
  });
  measure("mach_wait_until", [&](uint64_t deadline) { mach_wait_until(deadline); });
  measure("wait, then spin 1 ms", [&](uint64_t deadline) {
    mach_wait_until(deadline - ticks(1e6));
    while (mach_absolute_time() < deadline) {
    }
  });
  measure("wait, then spin 4 ms", [&](uint64_t deadline) {
    mach_wait_until(deadline - ticks(4e6));
    while (mach_absolute_time() < deadline) {
    }
  });
  thread_time_constraint_policy_data_t policy{};
  policy.period = uint32_t(ticks(frame));
  policy.computation = uint32_t(ticks(frame * 0.5));
  policy.constraint = uint32_t(ticks(frame));
  policy.preemptible = true;
  kern_return_t result = thread_policy_set(
      mach_thread_self(), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&policy,
      THREAD_TIME_CONSTRAINT_POLICY_COUNT);
  if (result == KERN_SUCCESS)
    measure("real-time thread", [&](uint64_t deadline) { mach_wait_until(deadline); });
  else
    printf("real-time policy refused: %d\n", result);
  return 0;
}

int main(int argc, char **argv) {
  if (argc == 2 && !strcmp(argv[1], "timers"))
    return timers();
  if (argc < 5 || strcmp(argv[1], "run")) {
    fputs("usage: folio-bench run <core.dylib> <ds|3ds> <game> [frames]\n"
          "       folio-bench timers\n",
          stderr);
    return 64;
  }
  bool ds = !strcmp(argv[3], "ds");
  int frames = argc > 5 ? atoi(argv[5]) : 3600;
  char scratch[] = "/tmp/folio-bench-XXXXXX";
  if (!mkdtemp(scratch))
    return 1;

  static const char *dsOptions[] = {
      "melonds_screen_layout1", "top-bottom",
      "melonds_number_of_screen_layouts", "1",
      "melonds_render_mode", "software",
      "melonds_jit_enable", "enabled",
      "melonds_touch_mode", "touch",
      "melonds_console_mode", "ds",
      "melonds_boot_mode", "direct",
      "melonds_sysfile_mode", "builtin",
      "melonds_mic_input", "silence",
      "melonds_network_mode", "disabled",
      "melonds_homebrew_sdcard", "disabled",
      nullptr};
  static const char *n3dsOptions[] = {
      "citra_graphics_api", "Software",
      "citra_layout_option", "default",
      "citra_resolution_factor", "1",
      "citra_use_cpu_jit", "enabled",
      "citra_analog_function", "c_stick",
      "citra_input_type", "none",
      nullptr};
  setenv("MELONDSDS_SKIP_ERROR_SCREEN", "1", 1);

  FolioConfig config{};
  config.corePath = argv[2];
  config.nameMatch = ds ? "melonds" : "azahar";
  config.gamePath = argv[4];
  config.systemDirectory = scratch;
  config.saveDirectory = scratch;
  config.options = ds ? dsOptions : n3dsOptions;
  config.referenceWidth = ds ? 256 : 400;
  config.referenceHeight = ds ? 384 : 480;
  config.screenCount = 2;
  config.screens[0] = ds ? FolioRect{0, 0, 256, 192} : FolioRect{0, 0, 400, 240};
  config.screens[1] = ds ? FolioRect{0, 192, 256, 192} : FolioRect{40, 240, 320, 240};
  config.touchScreen = 1;
  if (const char *error = folioOpen(&config)) {
    fprintf(stderr, "%s\n", error);
    return 2;
  }
  printf("%s, %.4f fps, %.1f Hz\n", folioCoreDescription(), folioFrameRate(),
         folioSampleRate());

  std::vector<double> times;
  std::vector<float> left(4096), right(4096);
  long audio = 0;
  int pictures = 0, last = -1;
  auto start = Clock::now();
  for (int i = 0; i < frames; i++) {
    folioSetButtons(i % 60 < 10 ? 1 << 8 : 0); // Tap A to get past menus.
    auto before = Clock::now();
    FolioStatus status = folioRunFrame();
    times.push_back(
        std::chrono::duration<double, std::micro>(Clock::now() - before).count());
    if (status != FolioRunning) {
      fprintf(stderr, "Stopped with status %d at frame %d\n", status, i);
      folioClose();
      return 3;
    }
    int buffer = folioVideoAcquire();
    pictures += buffer != last;
    last = buffer;
    int n;
    while ((n = folioAudioRead(left.data(), right.data(), 4096)) > 0)
      audio += n;
  }
  double seconds = std::chrono::duration<double>(Clock::now() - start).count();
  // Count distinct colours on the top screen as proof that it drew something.
  std::vector<uint32_t> top((uint32_t *)folioVideoStorage(last, 0),
                            (uint32_t *)folioVideoStorage(last, 0) +
                                config.screens[0].width * config.screens[0].height);
  std::sort(top.begin(), top.end());
  long colours = std::unique(top.begin(), top.end()) - top.begin();
  printf("%d frames in %.2f s: %.1f fps, %.1fx real time\n", frames, seconds,
         frames / seconds, frames / seconds / folioFrameRate());
  printf("%d new pictures, %ld audio frames, %ld colours on the top screen\n",
         pictures, audio, colours);
  report("frame time", times);
  folioClose();
  std::string cleanup = std::string("rm -rf '") + scratch + "'";
  return system(cleanup.c_str()) ? 1 : 0;
}
