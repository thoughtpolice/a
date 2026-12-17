// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

// The C++ providers of the library's externs (Tuna/Externs.lean), which the
// simulators that `tuna cpp` prints call for every instance of a library
// extern. Each class is the dual of its Lean specification: the same state,
// the same results, the same tick and reset, and a `show()` that prints
// exactly what the specification's `format` prints, so that the plain trace
// of the simulator is the one of `tuna run --plain`.
//
// A provider of an extern with interface I has, per value method `m`,
// `bool m(arg, ret&)`; per action method `m`, `bool m_ready(arg) const`,
// whether it would accept the call (asked on the state the cycle started
// in), and `bool m(arg)`, the call, applied at the commit, which refuses and
// changes nothing if it would not accept it; then `on_tick()`, at every tick
// of the instance's clock after the cycle's calls, `on_reset()`, at every
// reset presented to the extern (one of the instance's clock: the generated
// commit and `async_reset` present no other), and `show()`
// (`Tuna.Cpp.providerNames`).
// Arguments and results are of the type the generated code computes a value
// of their width in (`Tuna.Cpp.cty`: a uint64_t up to 64 bits, a u128 up to
// 128, a tuna::wide above): every method of the externs of fixed widths
// here has at most 64 bits, so a uint64_t, the value in the low bits and the
// bits above 0; `bram`'s, generic in their widths, take any integer type.
//
// An extern generic in its widths (`bram`) is a class template of its
// parameters (`Extern.cppParams`): an instance is a `bram<9, 8>`, and one with
// an image is constructed with it, `{{0x0ull, 0x13ull}, ...}`.
//
// A provider knows no clock. A library extern is generic in its clock (a
// design puts its methods on any one clock), and the code `tuna cpp`
// generates for an instance calls `on_tick()` only at the ticks of that
// instance's clock: its `e_tick(clock_id c)` tests `c`.
//
// Adding an extern: its specification in Tuna/Externs.lean, a class here of
// the extern's name, and a design that uses it with a `sim-*` test that
// compares the traces (see notes/design.md, "Externs").

#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <initializer_list>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace tuna::ext {

namespace detail {

// A value of w bits (w <= 64) as Lean's BitVec prints it, as the traces do:
// 0x2a#8, as many hexadecimal digits as the width needs, one at width 0.
inline std::string hex(std::uint64_t v, unsigned w) {
  const unsigned digits = w == 0 ? 1 : (w + 3) / 4;
  std::string s = "0x";
  for (unsigned i = digits; i-- > 0;) s += "0123456789abcdef"[(v >> (4 * i)) & 15];
  return s + "#" + std::to_string(w);
}

// 64-bit FNV-1a of the hash h and then the word v of w bits (w <= 64): its
// (w + 7) / 8 bytes, the least significant first, as Lean's
// `Externs.fnvWord` and the generated program's `entries` digest a memory.
inline std::uint64_t fnv_word(std::uint64_t h, std::uint64_t v, unsigned w) {
  for (unsigned k = 0; k < (w + 7) / 8; k++) {
    h ^= (v >> (8 * k)) & 0xffull;
    h *= 0x100000001b3ull;
  }
  return h;
}

// The offset basis of 64-bit FNV-1a (`Externs.fnvBasis`).
constexpr std::uint64_t fnv_basis = 0xcbf29ce484222325ull;

// A digest as the trace prints it: 0x and sixteen hexadecimal digits.
inline std::string digest(std::uint64_t h) {
  std::string s = "0x";
  for (unsigned i = 16; i-- > 0;) s += "0123456789abcdef"[(h >> (4 * i)) & 15];
  return s;
}

}  // namespace detail

// `tick` (`Externs.Tick.denot`): the number of ticks of its clock since the
// start or the last reset, modulo 2^32.
struct tick {
  std::uint32_t ticks = 0;

  bool count(std::uint64_t, std::uint64_t& ret) const {
    ret = ticks;
    return true;
  }
  void on_tick() { ticks++; }
  void on_reset() { ticks = 0; }
  std::string show() const { return detail::hex(ticks, 32); }
};

// `random` (`Externs.Random.denot`): Marsaglia's xorshift32 from 0x12345678,
// a step at every tick of its clock. `seed v` replaces the state with v, or
// with the initial seed if v is 0, before the tick of its cycle advances it.
struct random {
  static constexpr std::uint32_t seed0 = 0x12345678u;
  std::uint32_t state = seed0;

  bool value(std::uint64_t, std::uint64_t& ret) const {
    ret = state;
    return true;
  }
  bool seed_ready(std::uint64_t) const { return true; }
  bool seed(std::uint64_t v) {
    state = v == 0 ? seed0 : std::uint32_t(v);
    return true;
  }
  void on_tick() {
    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
  }
  void on_reset() { state = seed0; }
  std::string show() const { return detail::hex(state, 32); }
};

// `ddr` (`Externs.Ddr.denot`): 2^16 words of 32 bits behind a read queue of
// 4 and a write queue of 2, with a latency of 4 cycles of its clock. A read gets the word
// as it is at the commit of its cycle, and its response is ready `latency`
// ticks later, at the head of the queue until `deq`; a write changes the word
// at the commit of its cycle and holds its place in the write queue for
// `latency` ticks. A reset empties the queues and the memory.
struct ddr {
  static constexpr unsigned latency = 4;
  static constexpr std::size_t read_depth = 4;
  static constexpr std::size_t write_depth = 2;
  // How many written entries `show()` prints.
  static constexpr std::size_t shown = 8;

  // A read in the queue: its data, and the ticks left before it is ready.
  struct pending_read {
    std::uint32_t data;
    unsigned left;
  };

  std::map<std::uint16_t, std::uint32_t> mem;  // the entries written
  std::vector<pending_read> reads;             // oldest first
  std::vector<unsigned> writes;                // ticks left, oldest first

  bool valid(std::uint64_t, std::uint64_t& ret) const {
    ret = ready() ? 1 : 0;
    return true;
  }
  bool data(std::uint64_t, std::uint64_t& ret) const {
    ret = ready() ? reads.front().data : 0;
    return true;
  }
  bool deq_ready(std::uint64_t) const { return ready(); }
  bool deq(std::uint64_t) {
    if (!ready()) return false;
    reads.erase(reads.begin());
    return true;
  }
  bool read_ready(std::uint64_t) const { return reads.size() < read_depth; }
  bool read(std::uint64_t a) {
    if (!read_ready(a)) return false;
    const auto it = mem.find(std::uint16_t(a));
    reads.push_back({it == mem.end() ? 0u : it->second, latency});
    return true;
  }
  // The argument is the address (16 bits) above the data (32 bits).
  bool write_ready(std::uint64_t) const { return writes.size() < write_depth; }
  bool write(std::uint64_t v) {
    if (!write_ready(v)) return false;
    mem[std::uint16_t(v >> 32)] = std::uint32_t(v);
    writes.push_back(latency);
    return true;
  }
  void on_tick() {
    for (pending_read& r : reads)
      if (r.left > 0) r.left--;
    writes.erase(std::remove_if(writes.begin(), writes.end(), [](unsigned n) { return n <= 1; }),
                 writes.end());
    for (unsigned& n : writes) n--;
  }
  void on_reset() {
    mem.clear();
    reads.clear();
    writes.clear();
  }
  // (reads [0x0000002a#32, 0x00000000#32 in 3], writes [in 2], mem
  // [0x0001#16: 0x0000002a#32]), as `Externs.Ddr.State.format` prints it.
  std::string show() const {
    std::string s = "(reads [";
    for (std::size_t i = 0; i < reads.size(); i++) {
      if (i > 0) s += ", ";
      s += detail::hex(reads[i].data, 32);
      if (reads[i].left > 0) s += " in " + std::to_string(reads[i].left);
    }
    s += "], writes [";
    for (std::size_t i = 0; i < writes.size(); i++) {
      if (i > 0) s += ", ";
      s += "in " + std::to_string(writes[i]);
    }
    s += "], mem [";
    std::size_t i = 0;
    for (const auto& [a, d] : mem) {
      if (i == shown) {
        s += ", ...";
        break;
      }
      if (i > 0) s += ", ";
      s += detail::hex(a, 16) + ": " + detail::hex(d, 32);
      i++;
    }
    return s + "])";
  }

 private:
  bool ready() const { return !reads.empty() && reads.front().left == 0; }
};

// `bram` (`Externs.Bram.denot`): a block RAM of 2^A words of D bits, its read
// registered: `read_req a` makes the output register the word at a at the
// commit, and `read_resp` reads the register as the cycle started;
// `write (a ++ w)`, the address above the word, replaces the word at a at the
// commit, after the cycle's read (read-first). A ROM is an instance whose
// design never calls `write`. Neither refuses, a tick changes nothing, and a
// reset changes nothing either: a block RAM has no reset. The words start as
// the image the instance is constructed with, every other 0.
template <unsigned A, unsigned D>
struct bram {
  static_assert(A >= 1 && A <= 20, "an address of 1 to 20 bits");
  static_assert(D >= 1 && D <= 64, "a word of 1 to 64 bits");
  static constexpr std::size_t words = std::size_t(1) << A;
  static constexpr std::uint64_t mask = D == 64 ? ~0ull : (1ull << D) - 1;

  std::vector<std::uint64_t> mem = std::vector<std::uint64_t>(words, 0);
  std::uint64_t out = 0;  // the output register

  bram() = default;
  // The image: (address, word) pairs; an address past the last word is
  // dropped and a word cut to D bits, as `Bram.State.ofImage` does.
  bram(std::initializer_list<std::pair<std::uint64_t, std::uint64_t>> image) {
    for (const auto& [a, v] : image)
      if (a < words) mem[a] = v & mask;
  }

  bool read_resp(std::uint64_t, std::uint64_t& ret) const {
    ret = out;
    return true;
  }
  template <class V> bool read_req_ready(const V&) const { return true; }
  template <class V> bool read_req(const V& a) {
    out = mem[std::size_t(a) & (words - 1)];
    return true;
  }
  // The argument is the address (A bits) above the word (D bits): a
  // uint64_t, or an unsigned __int128 when A + D > 64.
  template <class V> bool write_ready(const V&) const { return true; }
  template <class V> bool write(const V& v) {
    mem[std::size_t(v >> D) & (words - 1)] = std::uint64_t(v) & mask;
    return true;
  }
  void on_tick() {}
  void on_reset() {}
  // (out 0x13#8, mem #fnv64 0x...), as `Externs.Bram.State.format` prints
  // it: the output register and the digest of every word.
  std::string show() const {
    std::uint64_t h = detail::fnv_basis;
    for (std::uint64_t w : mem) h = detail::fnv_word(h, w, D);
    return "(out " + detail::hex(out, D) + ", mem #fnv64 " + detail::digest(h) + ")";
  }
};

}  // namespace tuna::ext
