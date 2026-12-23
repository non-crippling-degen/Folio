// SPDX-License-Identifier: GPL-3.0-or-later
#include "../Sources/FolioCore/Host.cpp"
#include <cassert>
int main() {
  for (int system = 0; system < 2; system++) {
    three = system;
    unsigned w = three ? 400 : 256, h = three ? 240 : 192;
    vector<uint32_t> inputFrame(w * h * 2), result(w * h);
    for (int i = 0; i < inputFrame.size(); i++)
      inputFrame[i] = 0xff000000 + i;
    present(inputFrame.data(), w, h * 2, w * 4);
    corePixels(result.data(), 0);
    assert(result[0] == inputFrame[0] &&
           result.back() == inputFrame[w * h - 1]);
    corePixels(result.data(), 1);
    assert(result[0] == inputFrame[w * h + (three ? 40 : 0)]);
    coreTouch(0, 0);
    sampled = pending.exchange(-1);
    assert(input(0, RETRO_DEVICE_POINTER, 0, 2) == 1);
    assert(input(0, RETRO_DEVICE_POINTER, 0, 1) > 0);
    coreTouch(-1, -1);
    sampled = touch.load();
    assert(!input(0, RETRO_DEVICE_POINTER, 0, 2));
    coreKeys(1);
    assert(input(0, 1, 0, RETRO_DEVICE_ID_JOYPAD_A) == 1);
    assert(input(0, 1, 0, RETRO_DEVICE_ID_JOYPAD_B) == 0);
    int16_t stereo[] = {16384, -16384};
    float left[2], right[2];
    sound(stereo, 1);
    assert(coreAudio(left, right, 2) == 1 && left[0] == .5 && right[0] == -.5 &&
           left[1] == 0);
  }
  three = false;
  static unsigned char raw[512] = {};
  memory = [](unsigned) -> void * { return raw; };
  length = [](unsigned) -> size_t { return sizeof(raw); };
  char dir[] = "/tmp/folio-test-XXXXXX";
  assert(mkdtemp(dir));
  path = string(dir) + "/test.sav";
  previous.assign(512, 0);
  raw[0] = 12;
  raw[511] = 34;
  assert(coreFlush());
  vector<uint8_t> check(512);
  assert(ifstream(path, ios::binary).read((char *)check.data(), 512));
  assert(memcmp(check.data(), raw, 512) == 0);
  ofstream(path, ios::app) << "!";
  raw[3] = 1;
  assert(!coreFlush());
  unlink(path.c_str());
  rmdir(dir);
  puts("Passed DS and 3DS frame separation, touch, buttons, audio, raw SRAM "
       "and save conflict tests.");
}
