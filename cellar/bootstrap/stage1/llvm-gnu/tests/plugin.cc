// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

#include <stdexcept>

// Throws out of this library, through a frame of the program's.
extern "C" void plugin(void (*callback)()) {
  try {
    callback();
  } catch (const std::runtime_error &) {
    throw 42;
  }
}
