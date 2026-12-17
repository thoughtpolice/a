// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The simulator of the `calls` design of Test/Cpp.lean with its extern as
// `calls.oracle` defines it: an accumulator of bytes, which `peek` reads,
// `clear` empties and `add` adds to unless the sum would overflow, and which
// counts the ticks it sees, of both clocks, which `ticks` reads; the reset
// `rstSum` empties the sum and `rstTicks` forgets the ticks. The model, which
// presents each reset to the extern since it has a method on each clock, is
// `cpp--bin cpp calls`, included without its `main`.

#define TUNA_NO_MAIN
#include "calls.inc"

namespace {

struct calls_externs : tuna::externs {
  uint64_t sum = 0;
  uint64_t ticks = 0;

  bool acc_peek(uint64_t, uint64_t& ret) override {
    ret = sum;
    return true;
  }
  bool acc_ticks(uint64_t, uint64_t& ret) override {
    ret = ticks;
    return true;
  }
  bool acc_clear_ready(uint64_t) override { return true; }
  bool acc_clear(uint64_t) override {
    sum = 0;
    return true;
  }
  bool acc_add_ready(uint64_t arg) override { return sum + arg <= 0xff; }
  bool acc_add(uint64_t arg) override {
    if (sum + arg > 0xff) return false;
    sum += arg;
    return true;
  }
  void acc_tick(tuna::clock_id) override { ticks = (ticks + 1) & 0xff; }
  void acc_reset(tuna::reset_id r) override {
    if (r == tuna::reset_id::rstSum) sum = 0;
    if (r == tuna::reset_id::rstTicks) ticks = 0;
  }
  std::string acc_show() override {
    return "(sum " + tuna::hex(sum, 8) + ", ticks " + tuna::hex(ticks, 8) + ")";
  }
};

}  // namespace

int main(int argc, char** argv) {
  calls_externs ext;
  return tuna::run(argc, argv, ext);
}
