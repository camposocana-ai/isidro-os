// iosayudante: how each frame is put together (shared by the board and the Mac self-test, so it is tested).
// Three 412x412 buffers: `layer` holds the slow background (sky, ring, buttons, cards), redrawn only when
// pet_staticKey() changes; two frame buffers take turns (double buffering). A frame copies back only the rows
// the live layer touched two frames ago, draws the bird and effects, and says which box the panel must get:
// what changed now plus what changed in the frame on screen (it has to be wiped). The box is rows AND columns
// (Dec 23 2026): the bird fills about half the width, so half as much is copied and sent.
#pragma once
#include <string.h>
#include "zumbi.h"

struct FramePipe {
  uint32_t* layer = nullptr; uint32_t* fb[2] = {nullptr, nullptr};
  uint32_t layerKey = 0, fbKey[2] = {1, 1};
  bool layerValid = false;
  int liveY0[2] = {0, 0}, liveY1[2] = {PET_H, PET_H}, liveX0[2] = {0, 0}, liveX1[2] = {PET_W, PET_W};
  int cur = 0;
#ifdef PET_FRAME_US   // the board times the two halves of a frame (PET? shows them)
  uint32_t usCopy = 0, usLive = 0, usStatic = 0;   // usStatic: the last time the background was redrawn
#endif
  uint32_t statics = 0;   // how many times the background has been redrawn
  // --- sliding between pages (Dec 23 2026, Isidro: "easy swipes and smooth"). Drawing a page takes the chip far
  // longer than a finger waits, so a swipe never draws: each page has a finished picture, kept in the panel's own
  // format (RGB565, already dithered), and while a swipe is under the finger or settling a frame is just two of those
  // pictures side by side, copied straight into the strips that go to the panel (slideRows). The page on screen
  // gives the picture it is showing; the others are drawn ahead of time by refreshOne(), one at a time, when the
  // board has a moment. Measured on the 1.8" board: see the README. With no buffers (snap null) nothing changes:
  // every swipe frame is drawn in full, as before.
  uint16_t* snap[PET_PAGES] = {};   // PET_W * PET_H each
  uint32_t* scratch = nullptr;      // one 32-bit page to draw a picture in before it is converted
  bool swapBytes = false;           // the byte order the panel wants (the board sets it)
  uint32_t snapKey[PET_PAGES] = {}; bool snapOk[PET_PAGES] = {}; bool sliding = false;
  int nPages = PET_PAGES;           // pages in the row right now (2 while Zumbi is hidden)
  int shown = 0;        // the page the last normal frame showed (a quick flick has already moved w.card on)
  int slA = 0, slXo = 0;   // this swipe frame: page slA from its column slXo, then page slA + 1
  uint32_t shots = 0;   // pictures drawn (PET? shows it: a number that keeps climbing means a page's key never rests)
  bool canSlide() const { if (!scratch) return false; for (int p = 0; p < PET_PAGES; p++) if (!snap[p]) return false; return true; }
  void shoot(const PetWorld& w, int p) {
    PetWorld& t = pet_pageWorld(w, p); Canvas cv; cv.attach(scratch, PET_W, PET_H);
    pet_drawStatic(cv, t); pet_drawLive(cv, t);
    to565(scratch, snap[p], PET_W, 0, PET_H, swapBytes);
    snapKey[p] = pet_staticKey(t); snapOk[p] = true; shots++;
  }
  // Brings ONE out-of-date picture up to date, nearest page first. True if it drew (that costs about a frame or two).
  bool refreshOne(const PetWorld& w) {
    if (!canSlide() || sliding || pet_sliding(w) || !pet_canSwipe(w)) return false;
    nPages = pet_pageCount(w);
    for (int d = 1; d < nPages; d++) for (int sg = -1; sg <= 1; sg += 2) {
      int p = w.card + sg * d; if (p < 0 || p >= nPages) continue;
      if (!snapOk[p] || snapKey[p] != pet_staticKey(pet_pageWorld(w, p))) { shoot(w, p); return true; }
    }
    return false;
  }
  void slideStep(PetWorld& w) {
    nPages = pet_pageCount(w);
    if (!sliding) {
      sliding = true;
      int c = shown, front = cur ^ 1;    // the picture on the screen right now becomes that page's picture
      if (c >= 0 && c < nPages && layerValid && fbKey[front] == layerKey) {
        to565(fb[front], snap[c], PET_W, 0, PET_H, swapBytes); snapOk[c] = true; snapKey[c] = layerKey; }
      fbKey[0] = fbKey[1] = ~layerKey;   // the panel is about to show something neither frame buffer holds
    }
    int px = (int)lroundf(w.cardPos * PET_W);            // where the screen's left edge is on the row of pages
    slA = px >= 0 ? px / PET_W : -1; slXo = px - slA * PET_W;
    for (int p = slA; p <= slA + 1; p++) if (p >= 0 && p < nPages && !snapOk[p] && (p == slA || slXo > 0)) shoot(w, p);
  }
  // `rows` rows of the current swipe frame, starting at row y, in the panel's format
  void slideRows(uint16_t* dst, int y, int rows) const {
    const uint16_t* A = slA >= 0 && slA < nPages ? snap[slA] : nullptr;
    const uint16_t* B = slXo > 0 && slA + 1 >= 0 && slA + 1 < nPages ? snap[slA + 1] : nullptr;
    const int nl = PET_W - slXo;
    for (int r = 0; r < rows; r++, y++) {   // past the first or last page the edge colour of the page carries on
      uint16_t* d = dst + r * PET_W;
      if (A) memcpy(d, A + y * PET_W + slXo, (size_t)nl * 2);
      else { uint16_t v = B ? B[y * PET_W] : 0; for (int x = 0; x < nl; x++) d[x] = v; }
      if (slXo > 0) {
        if (B) memcpy(d + nl, B + y * PET_W, (size_t)slXo * 2);
        else { uint16_t v = A ? A[y * PET_W + PET_W - 1] : 0; for (int x = 0; x < slXo; x++) d[nl + x] = v; }
      }
    }
  }

  // draws the next frame; returns its buffer and the box [x0, x1) x [y0, y1) to send to the panel.
  // During a page swipe (with the pictures above) it returns null: the frame is then read with slideRows().
  uint32_t* compose(PetWorld& w, int& x0, int& y0, int& x1, int& y1) {
    Canvas cv; x0 = 0; x1 = PET_W;
    if (canSlide() && pet_sliding(w)) { slideStep(w); y0 = 0; y1 = PET_H; return nullptr; }
    sliding = false; shown = w.card;
    uint32_t key = pet_staticKey(w);
#ifdef PET_FRAME_US
    uint32_t u0 = PET_FRAME_US();
#endif
    if (!layerValid || key != layerKey) { cv.attach(layer, PET_W, PET_H); pet_drawStatic(cv, w); layerKey = key; layerValid = true; statics++;
#ifdef PET_FRAME_US
      usStatic = PET_FRAME_US() - u0; u0 += usStatic;
#endif
    }
    uint32_t* f = fb[cur];
    bool full = pet_fullFrame(w) || fbKey[cur] != layerKey || fbKey[cur ^ 1] != layerKey;
    if (full) memcpy(f, layer, (size_t)PET_W * PET_H * 4);
    else if (liveY1[cur] > liveY0[cur]) { const int a = liveX0[cur], n = liveX1[cur] - a;
      for (int y = liveY0[cur]; y < liveY1[cur]; y++) memcpy(f + y * PET_W + a, layer + y * PET_W + a, (size_t)n * 4); }
    cv.attach(f, PET_W, PET_H); cv.resetDirty();
#ifdef PET_FRAME_US
    uint32_t u1 = PET_FRAME_US(); usCopy = u1 - u0;
#endif
    pet_drawLive(cv, w);
#ifdef PET_FRAME_US
    usLive = PET_FRAME_US() - u1;
#endif
    int d0 = cv.dirtyY0 < 0 ? 0 : cv.dirtyY0, d1 = cv.dirtyY1 > PET_H ? PET_H : cv.dirtyY1;
    int e0 = cv.dirtyX0 < 0 ? 0 : cv.dirtyX0, e1 = cv.dirtyX1 > PET_W ? PET_W : cv.dirtyX1;
    bool any = d0 < d1 && e0 < e1;
    if (full) { y0 = 0; y1 = PET_H; }
    else {
      int o = cur ^ 1;
      y0 = any ? d0 : PET_H; y1 = any ? d1 : 0; x0 = any ? e0 : PET_W; x1 = any ? e1 : 0;
      if (liveY1[o] > liveY0[o]) {
        if (liveY0[o] < y0) y0 = liveY0[o];
        if (liveY1[o] > y1) y1 = liveY1[o];
        if (liveX0[o] < x0) x0 = liveX0[o];
        if (liveX1[o] > x1) x1 = liveX1[o];
      }
      if (x1 <= x0 || y1 <= y0) { x0 = x1 = y0 = y1 = 0; }
    }
    liveY0[cur] = any ? d0 : 0; liveY1[cur] = any ? d1 : 0;   // where this buffer now differs from the layer
    liveX0[cur] = any ? e0 : 0; liveX1[cur] = any ? e1 : 0;
    fbKey[cur] = layerKey;
    cur ^= 1;
    return f;
  }
};
