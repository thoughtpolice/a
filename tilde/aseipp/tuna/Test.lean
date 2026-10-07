-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna
-- Lets `#guard` run `greet` while this module elaborates.
meta import Tuna

theorem greet_eq (name : String) : Tuna.greet name = s!"hello, {name}" := rfl

#guard Tuna.greet "tuna" == "hello, tuna"
