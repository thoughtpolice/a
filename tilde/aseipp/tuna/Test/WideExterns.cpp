// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The simulator of the `wideState` design of Test/Cpp.lean with its extern as
// `wideState.oracle` defines it: a ring of 256 bits, which `peek` reads xored
// with the low 256 bits of its 300-bit argument, `push` shifts up by a word and
// xors its 192-bit argument into, refusing one whose top bit is set, and every
// tick adds 1 to. The methods take and return `tuna::wide` values, as the
// generated `externs` declares them for methods of more than 128 bits. The
// model is `cpp--bin cpp wideState`, included without its `main`.

#define TUNA_NO_MAIN
#include "wideState.inc"

namespace {

struct wide_externs : tuna::externs {
  tuna::wide<256> ring{0x0123456789abcdefull, 0x0123456789abcdefull, 0x0123456789abcdefull,
                       0x0123456789abcdefull};

  bool ring_peek(tuna::wide<300> arg, tuna::wide<256>& ret) override {
    ret = ring ^ tuna::wide<256>(arg);
    return true;
  }
  bool ring_push_ready(tuna::wide<192> arg) override { return arg.bit(191) == 0; }
  bool ring_push(tuna::wide<192> arg) override {
    if (arg.bit(191)) return false;
    ring = (ring << 64u) ^ tuna::wide<256>(arg);
    return true;
  }
  void ring_tick(tuna::clock_id) override { ring = ring + tuna::wide<256>{1}; }
  std::string ring_show() override { return tuna::hex(ring, 256); }
};

}  // namespace

int main(int argc, char** argv) {
  wide_externs ext;
  return tuna::run(argc, argv, ext);
}
