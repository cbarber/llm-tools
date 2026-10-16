#!/usr/bin/env bats
# jq filters are single-quoted on purpose.
# shellcheck disable=SC2016

HERE="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
STATUS="$HERE/context-status"
TEMPLATE="$HERE/../../agents/claude-code/settings.template.json"

# show SESSION_ID [CURRENT_USAGE_JSON]
show() {
  local input
  input=$(jq -n --arg s "$1" --argjson u "${2:-null}" \
    '{session_id: $s, context_window: {context_window_size: 200000, current_usage: $u}}')
  run "$STATUS" <<<"$input"
}

@test "the line shows the context size" {
  show s1 '{"input_tokens": 2, "cache_read_input_tokens": 141000, "cache_creation_input_tokens": 1000, "output_tokens": 300}'
  [ "$status" -eq 0 ]
  [ "$output" = "ctx 142k/200k (71%)" ]
}

@test "an unknown window size shows the size alone" {
  run "$STATUS" <<<'{"session_id": "s1", "context_window": {"current_usage": {"input_tokens": 5000}}}'
  [ "$status" -eq 0 ]
  [ "$output" = "ctx 5k" ]
}

@test "unknown usage shows no size" {
  show s1
  [ "$status" -eq 0 ]
  [ "$output" = "ctx –" ]
}

@test "the template wires the status line" {
  run jq -c '.statusLine' "$TEMPLATE"
  [ "$output" = '{"type":"command","command":"context-status"}' ]
}
