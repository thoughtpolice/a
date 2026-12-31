#!/usr/bin/env python3
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Tests which buck2 commands session-env.sh marks as Claude's own."""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SESSION_ENV = Path(sys.argv.pop(1)).resolve()
MARK = ["--agent-context", "direct_call=true", "--agent-context", "id=claude_code"]


class SessionEnvTests(unittest.TestCase):
    def run_bash(self, command):
        """Run command after session-env.sh; return the arguments buck2 got."""
        with tempfile.TemporaryDirectory() as tmp:
            stub = Path(tmp, "buck2")
            stub.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit 3\n')
            stub.chmod(0o755)
            script = Path(tmp, "script.sh")
            script.write_text('buck2 build "a b"\n')
            env = dict(os.environ, PATH=f"{tmp}:{os.environ['PATH']}", SCRIPT=str(script))
            result = subprocess.run(
                ["bash", "-c", f'. "$0"\n{command}', str(SESSION_ENV)],
                env=env, stdout=subprocess.PIPE, text=True,
            )
        self.assertEqual(result.returncode, 3)
        return result.stdout.splitlines()

    def test_marks_a_direct_command(self):
        self.assertEqual(self.run_bash('buck2 build "a b"'), MARK + ["build", "a b"])

    def test_leaves_a_script_unmarked(self):
        self.assertEqual(self.run_bash('bash "$SCRIPT"'), ["build", "a b"])


if __name__ == "__main__":
    unittest.main()
