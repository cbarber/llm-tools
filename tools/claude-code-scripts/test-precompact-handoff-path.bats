#!/usr/bin/env bats
# The packaged hook must consult the work record whatever PATH Claude Code
# launches it with. Runs against the build output, as the package's install
# check does.

setup() {
  [[ -n "${PRECOMPACT_HANDOFF_BIN:-}" ]] || skip "needs PRECOMPACT_HANDOFF_BIN, the packaged precompact-handoff"
  export WORK_RECORD_HOME="$BATS_TEST_TMPDIR/store" HERDR_ENV=1 HERDR_PANE_ID=w9:p9
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  A="$BATS_TEST_TMPDIR/a"
  mkdir -p "$A"
  git -C "$A" init -q -b main
  git -C "$A" commit -q --allow-empty -m root
  work-record --cwd "$A" init '.coordinator.session_id = "s1" | .next_action = "implement TASK-1"' >/dev/null
}

@test "work-record is found without the caller's PATH" {
  run env PATH="$(dirname "$BASH")" "$PRECOMPACT_HANDOFF_BIN" <<<"{\"cwd\": \"$A\", \"session_id\": \"s1\", \"trigger\": \"auto\"}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"/mojo-handoff"* ]]
}
