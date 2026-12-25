// Protocol v4 (Dec 20 2026, review A2/D23, Isidro: "Yes, start in that order (Recommended)"): network packets to the
// finger board carry a counter and a tag made with the board's own 16-byte key, so only our senders can drive it.
//
// Wire format (UDP 4210, one packet):   #<counter> <tag> <commands>
//   counter   decimal, 1..2^63. Senders use MICROSECONDS SINCE 1970 (max(now, last + 1)): a restarted sender is ahead
//             by itself, nothing to persist on the phone or the Mac. Two senders share a board fine while their clocks
//             agree to well under a tap (NTP does).
//   tag       16 lowercase hex = the first 8 bytes of HMAC-SHA256(key, BE64(counter) || commands as sent).
//   commands  the usual commands, ';' between them (may be empty).
// Keyed board: refuses an untagged packet or a bad tag ("ERR auth"), refuses counter <= the last accepted ("ERR old"),
// except the very same packet again (same counter and tag): that is a resend after a lost reply, it gets the first
// reply and is NOT run twice (this replaces v3's "#id"). The last counter survives a restart: the board stores a floor
// that runs AHEAD (15 s of counter) in front of what it accepted, refreshed after the reply when it gets within
// REFRESH of the floor, so the flash write is never in a tap's way except for the first packet after 15 s of silence.
// A power cut therefore locks the senders out for at most 15 s; a controlled restart (R, MODE, update) stores the exact
// last counter and locks nobody out.
// Unkeyed board: everything works as before (v3); a v4-tagged packet is run once per counter, like "#id".
// The key is set over USB serial only ("KEY <32 hex>"), never sent back ("KEY?" says set/unset).
//
// This header is plain C++ (no Arduino): the board and the Mac test (test/host/auth_test.cpp) build the same code.
// The platform supplies fa_hmac_sha256() (mbedtls/PSA on the board, CommonCrypto on the Mac).
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>

bool fa_hmac_sha256(const uint8_t key[16], const uint8_t* msg, size_t n, uint8_t out[32]);

namespace fa {
constexpr uint64_t AHEAD = 15000000ULL;     // stored floor = last accepted + 15 s (counter is in microseconds)
constexpr uint64_t REFRESH = 10000000ULL;   // refresh it (after the reply) once the last accepted is within 10 s of it
constexpr size_t MAX_CMDS = 520;            // the board reads at most 511 bytes a packet

enum Result {
  PLAIN,       // not a v4 packet, board unkeyed: run it the old way (v3 "#id" handling included)
  RUN,         // run cmds/cmdLen
  DUPLICATE,   // the same packet again: answer with the cached reply, run nothing
  NEED_TAG,    // keyed board, untagged packet
  BAD_TAG,     // keyed board, tag doesn't match
  OLD          // keyed board, counter not newer than the last accepted
};

struct Parsed { bool v4 = false; uint64_t ctr = 0; uint8_t tag[8] = {0}; const char* cmds = nullptr; size_t cmdLen = 0; };

inline int hexv(char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }

// "#<1-19 digits> <16 hex>[ <commands>]" -> v4. Anything else -> v4 = false (cmds = the whole packet).
inline Parsed parse(const char* p, size_t n) {
  Parsed r; r.cmds = p; r.cmdLen = n;
  if (n < 1 || p[0] != '#') return r;
  size_t i = 1; uint64_t c = 0; int digits = 0;
  while (i < n && p[i] >= '0' && p[i] <= '9' && digits < 19) { c = c * 10 + (uint64_t)(p[i] - '0'); i++; digits++; }
  if (digits == 0 || i >= n || p[i] != ' ' || c == 0) return r;
  i++;
  if (n - i < 16) return r;
  uint8_t t[8];
  for (int k = 0; k < 8; k++) { int a = hexv(p[i + 2 * k]), b = hexv(p[i + 2 * k + 1]); if (a < 0 || b < 0) return r; t[k] = (uint8_t)(a << 4 | b); }
  i += 16;
  if (i < n && p[i] != ' ') return r;
  if (i < n) i++;
  r.v4 = true; r.ctr = c; memcpy(r.tag, t, 8); r.cmds = p + i; r.cmdLen = n - i;
  return r;
}

// tag = first 8 bytes of HMAC-SHA256(key, BE64(ctr) || cmds)
inline bool tagFor(const uint8_t key[16], uint64_t ctr, const char* cmds, size_t n, uint8_t tag[8]) {
  if (n > MAX_CMDS) return false;
  uint8_t msg[8 + MAX_CMDS], mac[32];
  for (int k = 0; k < 8; k++) msg[k] = (uint8_t)(ctr >> (56 - 8 * k));
  memcpy(msg + 8, cmds, n);
  if (!fa_hmac_sha256(key, msg, 8 + n, mac)) return false;
  memcpy(tag, mac, 8);
  return true;
}

inline bool sameTag(const uint8_t a[8], const uint8_t b[8]) { uint8_t d = 0; for (int k = 0; k < 8; k++) d |= a[k] ^ b[k]; return d == 0; }

inline void hex16(const uint8_t t[8], char out[17]) { const char* h = "0123456789abcdef"; for (int k = 0; k < 8; k++) { out[2 * k] = h[t[k] >> 4]; out[2 * k + 1] = h[t[k] & 15]; } out[16] = 0; }

struct State {
  bool keyed = false;
  uint8_t key[16] = {0};
  uint64_t last = 0;          // last accepted counter (after a restart: the stored floor)
  uint64_t floorSaved = 0;    // what is stored; the board refuses counters <= this after a restart
  bool haveLast = false; uint8_t lastTag[8] = {0};

  // Boot: the stored floor (0 = none).
  void begin(bool hasKey, const uint8_t k[16], uint64_t storedFloor) {
    keyed = hasKey; if (hasKey) memcpy(key, k, 16); else memset(key, 0, 16);
    floorSaved = storedFloor; last = storedFloor; haveLast = false;
  }

  // Decide what to do with one network packet. persistFirst: store floorFor() BEFORE running (rare: the counter is past
  // the stored floor, i.e. the first packet after AHEAD of silence or after a restart).
  Result check(const char* pkt, size_t n, Parsed& p, bool& persistFirst) {
    persistFirst = false;
    p = parse(pkt, n);
    if (!keyed) {
      if (!p.v4) return PLAIN;
      if (haveLast && p.ctr == last && sameTag(p.tag, lastTag)) return DUPLICATE;
      last = p.ctr; memcpy(lastTag, p.tag, 8); haveLast = true;
      return RUN;
    }
    if (!p.v4) return NEED_TAG;
    uint8_t want[8];
    if (!tagFor(key, p.ctr, p.cmds, p.cmdLen, want) || !sameTag(want, p.tag)) return BAD_TAG;
    if (haveLast && p.ctr == last && sameTag(p.tag, lastTag)) return DUPLICATE;
    if (p.ctr <= last) return OLD;
    last = p.ctr; memcpy(lastTag, p.tag, 8); haveLast = true;
    persistFirst = last >= floorSaved;
    return RUN;
  }
  uint64_t floorFor() const { return last + AHEAD; }
  // After the reply: true when the stored floor should move up (store floorFor(), then call stored()).
  bool wantRefresh() const { return keyed && last + REFRESH > floorSaved; }
  void stored(uint64_t f) { floorSaved = f; }
};
}  // namespace fa
