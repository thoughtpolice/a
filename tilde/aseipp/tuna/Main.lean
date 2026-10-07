-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Tuna

def main (args : List String) : IO Unit :=
  IO.println (Tuna.greet (args.headD "tuna"))
