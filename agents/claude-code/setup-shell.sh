#!/usr/bin/env bash
set -euo pipefail

source "${TOOLS_DIR}/setup-shared-aliases.sh"

export AGENT_ENV_CONFIG_DIR="${HOME}/.config/claude"
source "${TOOLS_DIR}/setup-shared-shell.sh"

# Claude Code supports browser auth as fallback when no API key is set.
if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
  echo "Note: No ANTHROPIC_API_KEY found. Claude Code will use browser authentication."
  echo "If you prefer API key auth, set ANTHROPIC_API_KEY in .env or ${AGENT_ENV_CONFIG_DIR}/.env"
fi

export SETTINGS_TEMPLATE="${SETTINGS_TEMPLATE}"

# Claude Code 2.1.358 honours permissions.denyInsteadOfPrompting from
# --settings but not from project settings, so each launch passes the
# checkout's local value there.
deny-prompts-settings() {
  jq -c 'select(.permissions.denyInsteadOfPrompting != null)
    | {permissions: {denyInsteadOfPrompting: .permissions.denyInsteadOfPrompting}}' \
    .claude/settings.local.json 2>/dev/null
}
export -f deny-prompts-settings

# Deliberately not named `claude`: bash exports functions into the sandbox as
# BASH_FUNC_<name>%%, so a wrapper shadowing the binary would re-enter
# agent-sandbox there and the nested launch dies in bubblewrap, which cannot map
# uids from the user namespace fence already created. Matches sandboxed-opencode.
if [[ "${AGENT_SANDBOX:-true}" == "true" ]] && [[ -x "$AGENT_SANDBOX_SCRIPT" ]]; then
  sandboxed-claude() {
    (
      settings=$(deny-prompts-settings) || settings=
      # agent-sandbox is a function, which exec would look up on PATH instead.
      exec "$AGENT_SANDBOX_SCRIPT" claude --allow-dangerously-skip-permissions --dangerously-skip-permissions ${settings:+--settings "$settings"} "$@"
    )
  }
  export -f sandboxed-claude
  # The sandbox bounds what rm can reach, so these unanswerable bypass-mode
  # prompts only stall unattended agents.
  export CLAUDE_CODE_DISABLE_INLINE_SHELL_RM_PROMPT=1
  export CLAUDE_CODE_DISABLE_SUBSTITUTION_RM_PROMPT=1
  # Names the agent in the trailer the sandbox's commit hook adds.
  export AUTHORED_BY_AGENT=claude-code
  # Herdr does not detect the sandboxed process as Claude without it, as for
  # sandboxed-opencode.
  [[ -n "${HERDR_PANE_ID:-}" ]] && export HERDR_AGENT=claude
fi

${SETUP_SETTINGS_SCRIPT}
settings=$(deny-prompts-settings) || settings=

if [[ -n "${IN_AGENT_SANDBOX:-}" ]]; then
  echo "Already in sandbox, starting Claude Code directly..."
  exec claude ${settings:+--settings "$settings"}
elif [[ "${AUTO_LAUNCH:-true}" == "true" ]]; then
  if declare -f sandboxed-claude >/dev/null 2>&1; then
    echo "Launching Claude Code in sandbox (disable with AGENT_SANDBOX=false)..."
    # Equivalent to sandboxed-claude, but exec'able: a function cannot be exec'd.
    exec "$AGENT_SANDBOX_SCRIPT" claude --allow-dangerously-skip-permissions --dangerously-skip-permissions ${settings:+--settings "$settings"}
  else
    exec claude ${settings:+--settings "$settings"}
  fi
else
  echo "Claude Code environment ready."
  if declare -f sandboxed-claude >/dev/null 2>&1; then
    echo "Run 'sandboxed-claude' to start (sandboxed)."
  else
    echo "Run 'claude' to start. Warning: sandbox is not available."
  fi
  echo "Available commands: notify, bd"
fi
