#!/usr/bin/env bats
# jq filters are single-quoted on purpose.
# shellcheck disable=SC2016

HERE="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
HOOK="$HERE/precompact-handoff"
TEMPLATE="$HERE/../../agents/claude-code/settings.template.json"

setup() {
  SCRATCH="$BATS_TEST_TMPDIR"
  export WORK_RECORD_HOME="$SCRATCH/store"
  mkdir -p "$SCRATCH/bin"
  ln -s "$HERE/../work-record" "$SCRATCH/bin/work-record"
  export PATH="$SCRATCH/bin:$PATH"
  unset HERDR_SOCKET_PATH HERDR_WORKSPACE_ID HERDR_TAB_ID
  export HERDR_ENV=1 HERDR_PANE_ID=w9:p9
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  A="$SCRATCH/a"
  mkdir -p "$A"
  git -C "$A" init -q -b main
  git -C "$A" commit -q --allow-empty -m root
  A=$(cd "$A" && pwd -P)
  work-record --cwd "$A" init '.coordinator.session_id = "s1" | .next_action = "reconcile TASK-1 implementer report"' >/dev/null
}

# precompact [TRIGGER [SESSION]]
precompact() {
  local input
  input=$(jq -n --arg cwd "$A" --arg t "${1:-auto}" --arg s "${2:-s1}" \
    '{hook_event_name: "PreCompact", session_id: $s, cwd: $cwd, trigger: $t, custom_instructions: null}')
  run bash -c 'cd / && "$1" <<<"$2"' _ "$HOOK" "$input"
}

request() {
  jq -c . "$(dirname "$(work-record --cwd "$A" path)")/handoff-request" 2>/dev/null || true
}

revision() {
  work-record --cwd "$A" read | jq '.revision'
}

proceeds() {
  [ "$status" -eq 0 ] && [ -z "$output" ] && [ -z "$(request)" ]
}

@test "an automatic compaction of the coordinating session is skipped once for a handoff" {
  precompact
  [ "$status" -eq 2 ]
  [[ "$output" == *"/mojo-handoff"* ]]
  [ "$(request)" = "$(jq -nc --argjson r "$(revision)" '{revision: $r, session_id: "s1", pane: "w9:p9"}')" ]
}

@test "a second compaction at the same record revision proceeds" {
  precompact
  [ "$status" -eq 2 ]
  precompact
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # A record write is a new state: its compaction is skipped once again.
  work-record --cwd "$A" record . >/dev/null
  precompact
  [ "$status" -eq 2 ]
  [ "$(request | jq '.revision')" = "$(revision)" ]
}

@test "a manual compaction proceeds" {
  precompact manual
  proceeds
}

@test "another session's compaction proceeds" {
  precompact auto s2
  proceeds
}

@test "outside a Herdr pane the compaction proceeds" {
  unset HERDR_ENV
  precompact
  proceeds
  export HERDR_ENV=1
  unset HERDR_PANE_ID
  precompact
  proceeds
}

@test "a pending human gate, complete work, or no record lets the compaction proceed" {
  work-record --cwd "$A" record '.human_gate = "decide"' >/dev/null
  precompact
  proceeds
  work-record --cwd "$A" record '.human_gate = null | .complete = true' >/dev/null
  precompact
  proceeds
  A="$SCRATCH"
  precompact
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "a current handoff lets the compaction proceed" {
  echo "Next: reconcile TASK-1" >"$SCRATCH/handoff.md"
  work-record --cwd "$A" handoff "$SCRATCH/handoff.md" >/dev/null
  precompact
  proceeds
}

@test "malformed input lets the compaction proceed" {
  run bash -c 'cd / && "$1" <<<"not json"' _ "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$(request)" ]
}

@test "the settings template runs the hook on automatic compaction" {
  run jq -r '.hooks.PreCompact[] | select(.matcher == "auto") | .hooks[].command' "$TEMPLATE"
  [ "$output" = precompact-handoff ]
}
