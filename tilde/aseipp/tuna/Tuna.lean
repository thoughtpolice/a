-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

namespace Tuna

@[expose] public def greet (name : String) : String :=
  s!"hello, {name}"

end Tuna
