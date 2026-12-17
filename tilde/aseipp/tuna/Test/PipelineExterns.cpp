// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The simulator of the `pipeline` example with its externs as
// `Examples.pipeline.oracle` defines them: on bytes, the input stream is the
// identity on the cycle count, `f1` adds one and `f2` doubles. The model is
// `tuna cpp --flatten pipeline`, included without its `main`.

#define TUNA_NO_MAIN
#include "pipeline.inc"

namespace {

struct pipeline_externs : tuna::externs {
  bool input_stream_apply(uint64_t arg, uint64_t& ret) override {
    ret = arg;
    return true;
  }
  bool f1_apply(uint64_t arg, uint64_t& ret) override {
    ret = (arg + 1) & 0xff;
    return true;
  }
  bool f2_apply(uint64_t arg, uint64_t& ret) override {
    ret = (arg * 2) & 0xff;
    return true;
  }
};

}  // namespace

int main(int argc, char** argv) {
  pipeline_externs ext;
  return tuna::run(argc, argv, ext);
}
