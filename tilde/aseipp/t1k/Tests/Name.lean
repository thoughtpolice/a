-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Name

open T1k

#guard Name.split? "def::foo" == some ("def", "foo")
#guard Name.split? "foo" == none
#guard Name.split? "std:::" == some ("std", ":")
#guard Name.split? "a:::b" == some ("a", ":b")
#guard Name.split? "a::b::c" == some ("a", "b::c")
#guard Name.split? "::" == some ("", "")
#guard Name.raw "std.io::println" == "println"
#guard Name.raw "->x" == "->x"
#guard Name.namespace? "std.io::println" == some "std.io"
#guard !Name.isQualified "->x"
#guard Name.qualify "def" "x" == "def::x"
#guard Name.decorate "->" "def::x" "" == "def::->x"
#guard Name.decorate "Z->" "def::x" "@" == "def::Z->x@"
#guard Name.decorate "" "x" "&" == "x&"
