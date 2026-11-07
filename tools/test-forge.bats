#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

TOOLS_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
FORGE_SCRIPT="${TOOLS_DIR}/forge"

# Fake gh serving runs from $FAKE_DIR/runs, one "id workflow conclusion
# visible_from_list_call" per line, and logging each call to $FAKE_DIR/calls.
write_fake_gh() {
  cat >"$TEST_BIN/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >>"$FAKE_DIR/calls"
jqf="" wf="" log=""
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    --jq) jqf=${args[$((i+1))]} ;;
    --workflow) wf=${args[$((i+1))]} ;;
    --log-failed) log=failed ;;
  esac
done
row_json() { printf '{"databaseId":%s,"workflowName":"%s","status":"completed","conclusion":"%s","url":"https://ci/%s"}' "$1" "$2" "$3" "$1"; }
case "$1 $2" in
  "run list")
    n=$(( $(cat "$FAKE_DIR/list-calls" 2>/dev/null || echo 0) + 1 ))
    echo "$n" >"$FAKE_DIR/list-calls"
    out="[" sep=""
    while read -r id w c from; do
      (( from <= n )) || continue
      [[ -z "$wf" || "$wf" == "$w" ]] || continue
      out+="$sep$(row_json "$id" "$w" "$c")"; sep=","
    done <"$FAKE_DIR/runs"
    jq -r "$jqf" <<<"$out]" ;;
  "run view")
    read -r id w c _ < <(awk -v id="$3" '$1 == id' "$FAKE_DIR/runs")
    if [[ -n "$log" ]]; then echo "failed log of $w"; exit 0; fi
    jq -r "$jqf" <<<"$(row_json "$id" "$w" "$c")" ;;
  "run watch")
    read -r _ _ c _ < <(awk -v id="$3" '$1 == id' "$FAKE_DIR/runs")
    [[ "$c" == success ]] ;;
  *) echo "fake gh: unhandled $*" >&2; exit 2 ;;
esac
EOF
  printf '%s\n' '#!/usr/bin/env bash' >"$TEST_BIN/sleep"
  chmod +x "$TEST_BIN/gh" "$TEST_BIN/sleep"
}

setup() {
  TEST_REPO=$(mktemp -d)
  TEST_BIN=$(mktemp -d)
  FAKE_DIR=$(mktemp -d)
  git -C "$TEST_REPO" init -q
  git -C "$TEST_REPO" remote add origin git@github.com:cbarber/project.git
  git -C "$TEST_REPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit -q --allow-empty -m base
  write_fake_gh
}

teardown() {
  rm -rf "$TEST_REPO" "$TEST_BIN" "$FAKE_DIR"
}

forge() {
  run env -u GITEA_TOKEN PATH="$TEST_BIN:$PATH" GH_TOKEN=test-token FAKE_DIR="$FAKE_DIR" \
    bash -c 'cd "$1"; shift; "$@"' _ "$TEST_REPO" "$FORGE_SCRIPT" "$@"
}

@test "pr ci waits for runs to register and fails when any run fails" {
  printf '%s\n' '1 pre-commit success 3' '2 linux failure 4' '3 harness success 4' >"$FAKE_DIR/runs"

  forge pr ci 7

  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-commit: success https://ci/1"* ]]
  [[ "$output" == *"linux: failure https://ci/2"* ]]
  [[ "$output" == *"harness: success https://ci/3"* ]]
  [ "$(grep -c '^gh run watch' "$FAKE_DIR/calls")" -eq 3 ]
}

@test "pr ci passes when every run passes" {
  printf '%s\n' '1 pre-commit success 1' '2 linux success 1' >"$FAKE_DIR/runs"

  forge pr ci 7

  [ "$status" -eq 0 ]
  [[ "$output" == *"linux: success https://ci/2"* ]]
}

@test "pr ci gives up when no run appears within the timeout" {
  printf '%s\n' '1 pre-commit success 99' >"$FAKE_DIR/runs"

  forge pr ci 7 --timeout 0

  [ "$status" -eq 1 ]
  [[ "$output" == *"No CI run found"*"after 0s"* ]]
}

@test "pr ci watches only the named workflow" {
  printf '%s\n' '1 pre-commit success 1' '2 linux failure 1' >"$FAKE_DIR/runs"

  forge pr ci 7 --workflow pre-commit

  [ "$status" -eq 0 ]
  run ! grep -q '^gh run watch 2' "$FAKE_DIR/calls"
}

@test "pr logs shows failed-job logs of each failed run" {
  printf '%s\n' '1 pre-commit success 1' '2 linux failure 1' '3 macos timed_out 1' >"$FAKE_DIR/runs"

  forge pr logs 7

  [ "$status" -eq 0 ]
  [[ "$output" == *"failed log of linux"*"failed log of macos"* ]]
  run ! grep -q '^gh run view 1' "$FAKE_DIR/calls"
}

@test "pr logs lists run states when none failed" {
  printf '%s\n' '1 pre-commit success 1' >"$FAKE_DIR/runs"

  forge pr logs 7

  [ "$status" -eq 0 ]
  [[ "$output" == *"No failed CI run"*"pre-commit: success https://ci/1"* ]]
}
