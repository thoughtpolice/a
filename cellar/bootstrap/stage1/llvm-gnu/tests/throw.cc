// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

#include <dlfcn.h>

#include <iostream>
#include <stdexcept>

// Loads the library its argument names, and exchanges exceptions with it.
int main(int, char **argv) {
  void *library = dlopen(argv[1], RTLD_NOW);
  if (!library) {
    std::cerr << dlerror() << "\n";
    return 1;
  }
  auto plugin = reinterpret_cast<void (*)(void (*)())>(dlsym(library, "plugin"));
  try {
    plugin([] { throw std::runtime_error("from the program"); });
  } catch (int value) {
    std::cout << "caught " << value << "\n";
    return value == 42 ? 0 : 2;
  }
  return 3;
}
