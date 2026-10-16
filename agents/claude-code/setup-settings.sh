#!/usr/bin/env bash

# Setup Claude Code settings.local.json for hooks
# Creates it from the template when absent, otherwise three-way merges
# template changes into it while keeping local edits.
# A hook event or group deleted locally stays deleted, so a hook the template
# later adds there does not arrive; setup warns once, when the template adds it.

set -euo pipefail

SETTINGS=".claude/settings.local.json"
# The template as last applied: the merge base that tells template changes
# apart from local edits.
BASE=".claude/.settings.local.base.json"

if ! jq empty "${SETTINGS_TEMPLATE}" 2>/dev/null; then
  echo "Warning: ${SETTINGS_TEMPLATE} is missing or not valid JSON; template changes not applied" >&2
  exit 0
fi

if [[ ! -f "$SETTINGS" ]]; then
  if ! { mkdir -p .claude && cp "${SETTINGS_TEMPLATE}" "$SETTINGS" &&
    cp -f "${SETTINGS_TEMPLATE}" "$BASE"; } 2>/dev/null; then
    echo "Warning: ${SETTINGS} could not be created from ${SETTINGS_TEMPLATE}" >&2
    exit 0
  fi
  echo "Created ${SETTINGS} from template"
  exit 0
fi

# A three-way merge, so template changes reach settings the user has edited
# without undoing those edits:
# - Values are wrapped ([] absent, [v] present) so a deletion is a value that
#   can win.
# - Local wins any conflict: the user's edit is the deliberate choice.
# - Array elements match by identity (hook groups by matcher, missing is "";
#   hooks by command), so an edited template hook replaces its old version
#   instead of landing beside it.
# - Hook groups sharing a matcher are first collapsed into one: Claude Code
#   runs them alike, and unique keys keep deletions from shifting pairs.
# - Without a base every template member counts as added, so a first merge
#   only fills in what is missing.
# shellcheck disable=SC2016
MERGE='
def element_key:
  if type == "object" and has("hooks") then {matcher: (.matcher // "")}
  elif type == "object" and has("command") then {command}
  else . end;
def collapse:
  reduce .[] as $g ([];
    if ($g | type) == "object" and ($g | has("hooks")) then
      (map(if type == "object" and has("hooks") then .matcher // "" else null end)
       | index($g.matcher // "")) as $i
      | if $i == null then . + [$g] else .[$i].hooks += $g.hooks end
    else . + [$g] end);
def norm:
  if type == "object" and (.hooks | type) == "object" then
    .hooks |= map_values(if type == "array" then collapse else . end)
  else . end;
def wrapped_member($v; $k): if $v | has($k) then [$v[$k]] else [] end;
def wrapped_match($a; $k): [$a[] | select(element_key == $k)][:1];
def merge3($b; $t; $o):
  if $o == $b then $t
  elif $t == $b then $o
  elif ($o | length) == 0 or ($t | length) == 0 then $o
  elif ($o[0] | type) == "object" and ($t[0] | type) == "object" then
    ($b[0] | if type == "object" then . else {} end) as $bv
    | ($o[0] | keys_unsorted)
      + [$t[0] | keys_unsorted[] | select(. as $k | $o[0] | has($k) | not)]
    | [reduce .[] as $k ({};
        merge3(wrapped_member($bv; $k); wrapped_member($t[0]; $k);
          wrapped_member($o[0]; $k)) as $r
        | if $r == [] then . else .[$k] = $r[0] end)]
  elif ($o[0] | type) == "array" and ($t[0] | type) == "array" then
    ($b[0] | if type == "array" then . else [] end) as $bv
    | [[$o[0][] as $e | ($e | element_key) as $k
        | merge3(wrapped_match($bv; $k); wrapped_match($t[0]; $k); [$e])[]]
       + [$t[0][] | element_key as $k
          | select(any($o[0][], $bv[]; element_key == $k) | not)]]
  else $o end;
merge3($base | map(norm); $tmpl | map(norm); [norm])[0]
'

base_file=/dev/null
if jq empty "$BASE" 2>/dev/null; then
  base_file=$BASE
fi

if ! merged=$(jq --slurpfile tmpl "${SETTINGS_TEMPLATE}" \
  --slurpfile base "$base_file" "$MERGE" "$SETTINGS") || [[ -z "$merged" ]]; then
  echo "Warning: ${SETTINGS} is not valid JSON; template changes not applied" >&2
  exit 0
fi

settings_changed=true
if [[ "$(jq -S . <<<"$merged")" == "$(jq -S . "$SETTINGS")" ]]; then
  settings_changed=false
fi
if ! $settings_changed && cmp -s "${SETTINGS_TEMPLATE}" "$BASE"; then
  exit 0
fi

# Template hooks absent from the base are additions; any the merge left out
# were kept out by a local deletion.
# shellcheck disable=SC2016
SUPPRESSED='
def hook_names:
  [(.hooks? // {}) | objects | to_entries[] | .key as $event
   | .value | arrays | .[] | objects | (.matcher // "") as $matcher
   | .hooks? | arrays | .[] | objects | select(has("command"))
   | "\($event)\(if $matcher == "" then "" else " [\($matcher)]" end): \(.command)"];
($tmpl[0] | hook_names) - ($base | map(hook_names) | add // []) - hook_names
| unique[]
'
suppressed=$(jq -r --slurpfile tmpl "${SETTINGS_TEMPLATE}" \
  --slurpfile base "$base_file" "$SUPPRESSED" <<<"$merged") || suppressed=

# Replace FILE with stdin by rename, keeping FILE's mode: the files are often
# read-only (copied from the Nix store). A symlink keeps pointing at its
# target, which is the file replaced.
replace() {
  local file=$1 tmp
  if [[ -L "$file" ]]; then
    file=$(readlink -f "$file") || return 1
  fi
  tmp=$(mktemp "${file}.XXXXXX" 2>/dev/null) || return 1
  cat >"$tmp"
  if [[ -f "$file" ]]; then
    chmod "$(stat -c %a "$file" 2>/dev/null || stat -f %Lp "$file")" "$tmp"
  fi
  mv "$tmp" "$file"
}

if $settings_changed && ! printf '%s\n' "$merged" | replace "$SETTINGS"; then
  echo "Warning: ${SETTINGS} is not writable; template changes not applied" >&2
  exit 0
fi
# Record the base only after the merge it describes is in place.
if ! replace "$BASE" <"${SETTINGS_TEMPLATE}"; then
  echo "Warning: ${BASE} is not writable; template changes may reapply" >&2
  exit 0
fi

if $settings_changed; then
  echo "Updated ${SETTINGS} from template"
fi
if [[ -n "$suppressed" ]]; then
  echo "Warning: template hooks not added because ${SETTINGS} deleted their hook event or group:" >&2
  while IFS= read -r hook; do
    echo "  ${hook}" >&2
  done <<<"$suppressed"
fi
