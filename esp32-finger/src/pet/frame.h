// iosayudante: how each frame is put together (shared by the board and the Mac self-test, so it is tested).
// Three 412x412 buffers: `layer` holds the slow background (sky, ring, buttons, cards), redrawn only when
// pet_staticKey() changes; two frame buffers take turns (double buffering). A frame copies back only the rows
// the live layer touched two frames ago, draws the bird and effects, and says which rows the panel must get:
// the rows changed now plus the rows changed in the frame on screen (they have to be wiped).
#pragma once
#include <string.h>
#include "zumbi.h"

struct FramePipe {
  uint32_t* layer = nullptr; uint32_t* fb[2] = {nullptr, nullptr};
  uint32_t layerKey = 0, fbKey[2] = {1, 1};
  bool layerValid = false;
  int liveY0[2] = {0, 0}, liveY1[2] = {PET_H, PET_H};
  int cur = 0;
  // draws the next frame; returns its buffer and the row range [y0, y1) to send to the panel
  uint32_t* compose(PetWorld& w, int& y0, int& y1) {
    Canvas cv;
    uint32_t key = pet_staticKey(w);
    if (!layerValid || key != layerKey) { cv.attach(layer, PET_W, PET_H); pet_drawStatic(cv, w); layerKey = key; layerValid = true; }
    uint32_t* f = fb[cur];
    bool full = pet_fullFrame(w) || fbKey[cur] != layerKey || fbKey[cur ^ 1] != layerKey;
    if (full) memcpy(f, layer, (size_t)PET_W * PET_H * 4);
    else if (liveY1[cur] > liveY0[cur]) memcpy(f + liveY0[cur] * PET_W, layer + liveY0[cur] * PET_W, (size_t)(liveY1[cur] - liveY0[cur]) * PET_W * 4);
    cv.attach(f, PET_W, PET_H); cv.resetDirty();
    pet_drawLive(cv, w);
    int d0 = cv.dirtyY0 < 0 ? 0 : cv.dirtyY0, d1 = cv.dirtyY1 > PET_H ? PET_H : cv.dirtyY1;
    bool any = d0 < d1;
    if (full) { y0 = 0; y1 = PET_H; }
    else {
      int o = cur ^ 1;
      y0 = any ? d0 : PET_H; y1 = any ? d1 : 0;
      if (liveY1[o] > liveY0[o]) { if (liveY0[o] < y0) y0 = liveY0[o]; if (liveY1[o] > y1) y1 = liveY1[o]; }
    }
    liveY0[cur] = any ? d0 : 0; liveY1[cur] = any ? d1 : 0;   // where this buffer now differs from the layer
    fbKey[cur] = layerKey;
    cur ^= 1;
    return f;
  }
};
