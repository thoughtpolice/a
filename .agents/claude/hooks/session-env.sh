# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Shell setup for the commands Claude runs. The SessionStart hook in
# settings.json copies this file into $CLAUDE_ENV_FILE, which Claude Code runs
# before each Bash command.

# Mark the buck2 commands Claude types itself: direct_call turns on the guards in
# .bucksettings.toml, and id the [agent_context] schema in .buckconfig, which
# buck2 ignores for a command whose only entry is direct_call. The function is
# not exported, on purpose: a script that runs buck2 (check.py, the commit hook,
# tdutil) can't answer a guard or state an intent, so its buck2 must stay
# unmarked. CODING_AGENT_METADATA would set the id too, but scripts inherit it.
buck2() {
    command buck2 --agent-context direct_call=true --agent-context id=claude_code "$@"
}
