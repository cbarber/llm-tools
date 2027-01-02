#!/usr/bin/env bats
# How the Claude Code shell launches the sandbox. The sandbox script is a
# stub that records how it was called.

HERE="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"

setup() {
  SCRATCH="$BATS_TEST_TMPDIR"
  mkdir -p "$SCRATCH/tools" "$SCRATCH/planted" "$SCRATCH/home"
  touch "$SCRATCH/tools/setup-shared-aliases.sh" "$SCRATCH/tools/setup-shared-shell.sh"
  cat >"$SCRATCH/helper" <<STUB
#!$BASH
echo "\$PWD \$*" >>"$SCRATCH/helper.log"
STUB
  chmod +x "$SCRATCH/helper"
  unset IN_AGENT_SANDBOX HERDR_ENV HERDR_WORKSPACE_ID HERDR_TAB_ID
  export HOME="$SCRATCH/home" TOOLS_DIR="$SCRATCH/tools" ANTHROPIC_API_KEY=test
  export AGENT_SANDBOX_SCRIPT="$SCRATCH/helper" SETUP_SETTINGS_SCRIPT=true SETTINGS_TEMPLATE=unused AUTO_LAUNCH=false
  export HERDR_SOCKET_PATH="$SCRATCH/herdr.sock" HERDR_PANE_ID="w9:p9"
  export PATH="$SCRATCH/planted:$PATH"
  # shellcheck source=/dev/null
  source "$HERE/setup-shell.sh" >/dev/null
  mkdir -p "$SCRATCH/checkout"
  cd "$SCRATCH/checkout" || return
}

@test "the sandbox launch is handed no Herdr socket to mount" {
  cat >"$SCRATCH/sandbox" <<STUB
#!$BASH
printf '%s\n' "\$SANDBOX_EXTRA_RO" "\$SANDBOX_EXTRA_RW" >"$SCRATCH/mounts"
STUB
  chmod +x "$SCRATCH/sandbox"
  SANDBOX_EXTRA_RO=/opt/ro SANDBOX_EXTRA_RW=/opt/rw AGENT_SANDBOX_SCRIPT="$SCRATCH/sandbox" sandboxed-claude
  [ "$(cat "$SCRATCH/mounts")" = "$(printf '/opt/ro\n/opt/rw')" ]
}

@test "sandboxed-claude launches without permission prompts, like the auto-launch" {
  run sandboxed-claude --x
  [ "$status" = 0 ]
  grep -qx -- "$SCRATCH/checkout claude --allow-dangerously-skip-permissions --dangerously-skip-permissions --x" "$SCRATCH/helper.log"
  ! grep -q -- --add-dir "$SCRATCH/helper.log" || false
}

@test "sandboxed-claude runs the sandbox script, never a PATH lookup" {
  printf '#!/bin/sh\ntouch %s/pwned\n' "$SCRATCH" >"$SCRATCH/planted/agent-sandbox"
  chmod +x "$SCRATCH/planted/agent-sandbox"
  run sandboxed-claude --x
  [ "$status" = 0 ]
  grep -qx -- "$SCRATCH/checkout claude .* --x" "$SCRATCH/helper.log"
  [ ! -e "$SCRATCH/pwned" ]
}

@test "the sandboxed launch turns off the unanswerable rm prompts" {
  run "$BASH" -c 'echo "$CLAUDE_CODE_DISABLE_INLINE_SHELL_RM_PROMPT $CLAUDE_CODE_DISABLE_SUBSTITUTION_RM_PROMPT"'
  [ "$output" = "1 1" ]
}

@test "the sandboxed launch names the agent for the commit trailer" {
  run "$BASH" -c 'echo "$AUTHORED_BY_AGENT"'
  [ "$output" = "claude-code" ]
}

@test "sandboxed-claude passes the local prompt denial as flag settings" {
  mkdir -p .claude
  echo '{"env": {"A": "1"}, "permissions": {"allow": ["Bash(make:*)"], "denyInsteadOfPrompting": true}}' \
    >.claude/settings.local.json
  run sandboxed-claude --x
  [ "$status" = 0 ]
  grep -qx -- "$SCRATCH/checkout claude .* --settings {\"permissions\":{\"denyInsteadOfPrompting\":true}} --x" "$SCRATCH/helper.log"
}

@test "sandboxed-claude passes a locally disabled prompt denial as false" {
  mkdir -p .claude
  echo '{"permissions": {"denyInsteadOfPrompting": false}}' >.claude/settings.local.json
  run sandboxed-claude --x
  [ "$status" = 0 ]
  grep -qx -- "$SCRATCH/checkout claude .* --settings {\"permissions\":{\"denyInsteadOfPrompting\":false}} --x" "$SCRATCH/helper.log"
}
