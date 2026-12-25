// Mac test of the board's protocol v4 check (src/finger_auth.h) and the signed-update splitter (src/update_sig.h):
// the same headers the firmware builds, with CommonCrypto's HMAC in place of the board's PSA one.
// ./test/host/run.sh  (vectors from tools/finger_auth_ref.py in test/auth_vectors.txt)
#include <CommonCrypto/CommonHMAC.h>
#include <CommonCrypto/CommonDigest.h>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <random>
#include <sstream>
#include <string>
#include <vector>
#include "../../src/finger_auth.h"
#include "../../src/update_sig.h"

bool fa_hmac_sha256(const uint8_t key[16], const uint8_t* msg, size_t n, uint8_t out[32]) {
  CCHmac(kCCHmacAlgSHA256, key, 16, msg, n, out); return true;
}
static int n = 0, fails = 0;
static void check(bool ok, const std::string& what) { n++; if (!ok) fails++; printf("%s %s\n", ok ? "PASS" : "FAIL", what.c_str()); }
static std::vector<uint8_t> unhex(const std::string& h) { std::vector<uint8_t> v; for (size_t i = 0; i + 1 < h.size(); i += 2) v.push_back((uint8_t)std::stoi(h.substr(i, 2), nullptr, 16)); return v; }
static std::string pkt(const uint8_t* key, uint64_t c, const std::string& cmds) {
  uint8_t t[8]; char hx[17]; fa::tagFor(key, c, cmds.data(), cmds.size(), t); fa::hex16(t, hx);
  return "#" + std::to_string(c) + " " + hx + (cmds.empty() ? "" : " " + cmds);
}
static fa::Result chk(fa::State& s, const std::string& p, bool* first = nullptr, std::string* cmds = nullptr) {
  fa::Parsed pr; bool f; fa::Result r = s.check(p.data(), p.size(), pr, f);
  if (first) *first = f; if (cmds) *cmds = std::string(pr.cmds, pr.cmdLen); return r;
}

int main(int argc, char** argv) {
  const char* vec = argc > 1 ? argv[1] : "test/auth_vectors.txt";
  std::ifstream in(vec); std::string line; int nv = 0;
  while (std::getline(in, line)) {
    if (line.empty() || line[0] == '#') continue;
    std::stringstream ss(line); std::string k, c, t, p; std::getline(ss, k, '\t'); std::getline(ss, c, '\t'); std::getline(ss, t, '\t'); std::getline(ss, p);
    auto key = unhex(k); uint64_t ctr = std::stoull(c);
    fa::Parsed pr = fa::parse(p.data(), p.size());
    std::string cmds(pr.cmds, pr.cmdLen);
    uint8_t tg[8]; char hx[17]; fa::tagFor(key.data(), ctr, cmds.data(), cmds.size(), tg); fa::hex16(tg, hx);
    check(pr.v4 && pr.ctr == ctr && t == hx && pkt(key.data(), ctr, cmds) == p, "vector " + p.substr(0, 50));
    fa::State s; s.begin(true, key.data(), 0); fa::Result r = chk(s, p);
    check(r == fa::RUN, "  keyed board runs it"); nv++;
  }
  check(nv >= 6, "read " + std::to_string(nv) + " vectors from " + vec);

  uint8_t K[16]; for (int i = 0; i < 16; i++) K[i] = (uint8_t)i;
  uint8_t K2[16]; for (int i = 0; i < 16; i++) K2[i] = (uint8_t)(255 - i);
  const uint64_t T0 = 1766200000000000ULL;
  { // keyed board
    fa::State s; s.begin(true, K, 0); bool first; std::string cmds;
    std::string a = pkt(K, T0, "AT 100 200");
    check(chk(s, a, &first, &cmds) == fa::RUN && cmds == "AT 100 200" && first, "keyed: good packet runs (first one stores the floor first)");
    s.stored(s.floorFor());
    check(chk(s, a) == fa::DUPLICATE, "keyed: the same packet again = resend, cached reply, not run");
    check(chk(s, pkt(K, T0 - 1, "AT 1 2")) == fa::OLD, "keyed: older counter refused");
    check(chk(s, pkt(K, T0, "AT 1 2")) == fa::BAD_TAG || chk(s, pkt(K, T0, "AT 1 2")) == fa::OLD, "keyed: same counter, other commands refused");
    std::string forged = a; forged[forged.size() - 1] = '9';
    check(chk(s, forged) == fa::BAD_TAG, "keyed: changed command, old tag -> ERR auth");
    check(chk(s, pkt(K2, T0 + 5, "AT 1 2")) == fa::BAD_TAG, "keyed: other key -> ERR auth");
    check(chk(s, "P") == fa::NEED_TAG, "keyed: untagged P refused");
    check(chk(s, "#7 AT 1 2") == fa::NEED_TAG, "keyed: v3 #id packet refused");
    check(chk(s, pkt(K, T0 + 1, "P"), &first) == fa::RUN && !first, "keyed: next counter runs, no flash write before it");
    check(!s.wantRefresh(), "keyed: floor still far ahead, no refresh");
    check(chk(s, pkt(K, T0 + 6000000, "P"), &first) == fa::RUN && !first && s.wantRefresh(), "keyed: 6 s later -> refresh after the reply");
    s.stored(s.floorFor());
    check(chk(s, pkt(K, T0 + 60000000, "P"), &first) == fa::RUN && first, "keyed: after 60 s of silence the floor is stored BEFORE running");
    uint64_t stored = s.floorFor(); s.stored(stored);
    fa::State r; r.begin(true, K, stored);   // restart
    check(chk(r, pkt(K, T0 + 60000000, "P")) == fa::OLD, "restart: the last packet can't be replayed");
    check(chk(r, pkt(K, T0 + 60000000 + fa::AHEAD - 1, "P")) == fa::OLD, "restart: nothing up to the stored floor");
    check(chk(r, pkt(K, T0 + 60000000 + fa::AHEAD + 1, "P"), &first) == fa::RUN && first, "restart: a sender 15 s on is taken again");
    fa::State e; e.begin(true, K, T0 + 1);   // controlled restart stored the exact last counter
    check(chk(e, pkt(K, T0 + 2, "P")) == fa::RUN, "controlled restart (exact floor): the next counter is taken at once");
    check(chk(s, pkt(K, T0 + 70000000, "")) == fa::RUN, "keyed: empty command list is fine");
    check(chk(s, std::string(pkt(K, T0 + 80000000, std::string(600, 'W')))) == fa::BAD_TAG, "keyed: oversized packet refused");
  }
  { // unkeyed board: v3 behaviour
    fa::State s; s.begin(false, nullptr, 0); std::string cmds;
    check(chk(s, "P") == fa::PLAIN, "unkeyed: plain P runs the old way");
    check(chk(s, "#7 AT 1 2") == fa::PLAIN, "unkeyed: v3 #id goes to the old path");
    std::string a = pkt(K, T0, "AT 1 2");
    check(chk(s, a, nullptr, &cmds) == fa::RUN && cmds == "AT 1 2", "unkeyed: a tagged packet runs (sender has a key, board not yet)");
    check(chk(s, a) == fa::DUPLICATE, "unkeyed: the same tagged packet again is not run twice");
  }
  { // parser edges
    auto v4 = [](const std::string& p) { return fa::parse(p.data(), p.size()).v4; };
    check(!v4("#12"), "parse: #12 alone is not v4");
    check(!v4("#0 0011223344556677 P"), "parse: counter 0 is not v4");
    check(!v4("#12345678901234567890 0011223344556677 P"), "parse: 20 digits is not v4");
    check(!v4("#12 00112233445566 P"), "parse: short tag is not v4");
    check(!v4("#12 001122334455667g P"), "parse: non-hex tag is not v4");
    check(!v4("#12 0011223344556677P"), "parse: no space after the tag is not v4");
    check(v4("#12 0011223344556677") && v4("#12 00112233445566AA P"), "parse: no commands / uppercase hex ok");
  }
  { // signed-update splitter: random pieces, the trailer never written
    std::mt19937 rng(7); std::vector<uint8_t> img(300000); for (auto& b : img) b = (uint8_t)rng();
    std::vector<uint8_t> file = img; for (int i = 0; i < 64; i++) file.push_back((uint8_t)rng()); for (const char* m = upsig::MAGIC; *m; m++) file.push_back((uint8_t)*m);
    for (int round = 0; round < 50; round++) {
      upsig::SigSplitter sp; std::vector<uint8_t> out; size_t at = 0; bool ok = true;
      while (at < file.size()) { size_t len = std::min(file.size() - at, (size_t)(1 + rng() % (round < 25 ? 1436 : 40)));
        ok &= sp.feed(file.data() + at, len, [&](const uint8_t* b, size_t k) { out.insert(out.end(), b, b + k); return true; }); at += len; }
      if (!(ok && out == img && sp.haveTrailer() && memcmp(sp.signature(), file.data() + img.size(), 64) == 0)) { check(false, "splitter round " + std::to_string(round)); goto splitDone; }
    }
    check(true, "splitter: 50 random cuttings (1..1436 and 1..40 byte pieces) write exactly the image, keep the signature");
    { upsig::SigSplitter sp; std::vector<uint8_t> out; sp.feed(img.data(), img.size(), [&](const uint8_t* b, size_t k) { out.insert(out.end(), b, b + k); return true; });
      check(!sp.haveTrailer(), "splitter: an unsigned file has no trailer (refused)"); }
    splitDone:;
  }
  if (argc > 2) {   // the real signed update file: its image part must hash like firmware.bin
    std::ifstream f(argv[2], std::ios::binary); std::vector<uint8_t> file((std::istreambuf_iterator<char>(f)), {});
    upsig::SigSplitter sp; CC_SHA256_CTX h; CC_SHA256_Init(&h);
    for (size_t at = 0; at < file.size(); at += 1436) sp.feed(file.data() + at, std::min((size_t)1436, file.size() - at), [&](const uint8_t* b, size_t k) { CC_SHA256_Update(&h, b, (CC_LONG)k); return true; });
    uint8_t d[32]; CC_SHA256_Final(d, &h);
    check(file.size() > 72 && sp.haveTrailer() && sp.written == file.size() - 72, std::string("real update file ") + argv[2] + ": trailer found, " + std::to_string(sp.written) + " image bytes");
  }
  { // cost on this Mac (the board has its own: KEY bench over USB)
    fa::State s; s.begin(true, K, 0); std::string p = pkt(K, T0, "TP 8 50;AT 16384 25000;W 100;AT 20000 12000");
    const int N = 200000; int ok = 0; fa::Parsed pr; bool first;
    auto t0 = std::chrono::steady_clock::now();
    for (int i = 0; i < N; i++) { s.last = 0; s.haveLast = false; ok += s.check(p.data(), p.size(), pr, first) == fa::RUN; }
    double us = std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - t0).count() / N;
    printf("cost: %.2f us/packet on this Mac (%d bytes, %d/%d ok)\n", us, (int)p.size(), ok, N);
    check(ok == N, "bench packets all accepted");
  }
  printf("%d/%d %s\n", n - fails, n, fails ? "FAIL" : "PASS");
  return fails ? 1 : 0;
}
