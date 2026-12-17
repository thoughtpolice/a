// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The simulator of the `resetDomains` example with its externs as
// `Examples.resetDomains.table` defines them: `accA`, on `clkA`, and `accB`, on
// `clkB`, accumulators of bytes that `peek` reads and `add` adds to, modulo
// 256, and that a reset puts back to 0, whatever its name. Which resets reach
// which accumulator is the model's to say, as the semantics': those declared on
// the clock of its methods, and no other. The model is `tuna cpp --flatten
// resetDomains`, included without its `main`.

#define TUNA_NO_MAIN
#include "resetDomains.inc"

namespace {

// One accumulator, as `resetDomains.accDenot` is on either clock.
struct accum {
  uint64_t sum = 0;

  bool peek(uint64_t& ret) const {
    ret = sum;
    return true;
  }
  bool add(uint64_t arg) {
    sum = (sum + arg) & 0xff;
    return true;
  }
  void reset() { sum = 0; }
  std::string show() const { return tuna::hex(sum, 8); }
};

struct reset_domains_externs : tuna::externs {
  accum a;
  accum b;

  bool accA_peek(uint64_t, uint64_t& ret) override { return a.peek(ret); }
  bool accA_add_ready(uint64_t) override { return true; }
  bool accA_add(uint64_t arg) override { return a.add(arg); }
  void accA_reset(tuna::reset_id) override { a.reset(); }
  std::string accA_show() override { return a.show(); }

  bool accB_peek(uint64_t, uint64_t& ret) override { return b.peek(ret); }
  bool accB_add_ready(uint64_t) override { return true; }
  bool accB_add(uint64_t arg) override { return b.add(arg); }
  void accB_reset(tuna::reset_id) override { b.reset(); }
  std::string accB_show() override { return b.show(); }
};

}  // namespace

int main(int argc, char** argv) {
  reset_domains_externs ext;
  return tuna::run(argc, argv, ext);
}
