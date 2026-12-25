// iosayudante signed updates (Dec 20 2026, review A3/D23): the update file is the app image followed by a 72-byte
// trailer: the ECDSA P-256 signature of SHA-256(app image) as raw r||s (64 bytes), then "IOSAYSG1".
// make-iosayudante.sh signs it with the key in ~/.config/iosayudante-sign/ (never in any build); the board holds only
// the public key (src/pet/update_pubkey.h).
// The board streams the upload: SigSplitter writes (and hashes) every byte except the last 72, which it keeps, so the
// trailer never lands in flash and the signature is checked before Update.end(). Plain C++: the Mac test builds it too.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>

namespace upsig {
constexpr size_t TRAILER = 72;
constexpr const char* MAGIC = "IOSAYSG1";

struct SigSplitter {
  uint8_t tail[TRAILER]; size_t tailN = 0; size_t written = 0;
  void reset() { tailN = 0; written = 0; }
  // write(const uint8_t*, size_t) -> bool; false stops (and feed returns false)
  template <class W> bool feed(const uint8_t* b, size_t n, W write) {
    size_t total = tailN + n, out = total > TRAILER ? total - TRAILER : 0;
    size_t t = out < tailN ? out : tailN;          // bytes of the held tail that go out now
    if (t && !write(tail, t)) return false;
    size_t c = out - t;                            // bytes of this piece that go out now
    if (c && !write(b, c)) return false;
    written += out;
    size_t keepOld = tailN - t;
    memmove(tail, tail + t, keepOld);
    memcpy(tail + keepOld, b + c, n - c);
    tailN = keepOld + (n - c);
    return true;
  }
  bool haveTrailer() const { return tailN == TRAILER && memcmp(tail + 64, MAGIC, 8) == 0; }
  const uint8_t* signature() const { return tail; }   // raw r||s, 64 bytes
};
}  // namespace upsig
