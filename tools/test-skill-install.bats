#!/usr/bin/env bats
# How shell entry installs this repo's skills into a shared skills directory,
# and the Claude Code shell its role agents into Claude Code's agents directory.

TOOLS="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"

setup() {
  TEST_HOME="$BATS_TEST_TMPDIR/home"
  SOURCE="$BATS_TEST_TMPDIR/skills"
  TARGET="$TEST_HOME/.agents/skills"
  AGENTS_SOURCE="$BATS_TEST_TMPDIR/agents"
  AGENTS_TARGET="$TEST_HOME/.claude/agents"
  mkdir -p "$TARGET" "$SOURCE/kept" "$SOURCE/dropped" "$BATS_TEST_TMPDIR/checkout" "$BATS_TEST_TMPDIR/bin"
  # The agent sandbox refuses rsync; the removal under test does not depend on it.
  printf '%s\n' '#!/usr/bin/env bash' 'src=${@: -2:1}' '[[ -d $src ]] && src=$src.' 'cp -fR "$src" "${@: -1}"' >"$BATS_TEST_TMPDIR/bin/rsync"
  chmod +x "$BATS_TEST_TMPDIR/bin/rsync"
  echo kept >"$SOURCE/kept/SKILL.md"
  echo dropped >"$SOURCE/dropped/SKILL.md"
  cp "$TOOLS/../agents/skills/retired" "$SOURCE/retired"
  mkdir -p "$AGENTS_SOURCE"
  echo kept >"$AGENTS_SOURCE/kept.md"
  echo dropped >"$AGENTS_SOURCE/dropped.md"
  cp "$TOOLS/../agents/claude-code/agents/retired" "$AGENTS_SOURCE/retired"
}

# Lets bats clean up the read-only skill directories.
teardown() {
  chmod -R u+w "$TEST_HOME"
}

# Enters the shell the way both agent shells do, with SOURCE as the repo's
# skills; CLAUDE_AGENTS_DIR set enters it as the Claude Code shell does.
enter_shell() {
  env HOME="$TEST_HOME" PATH="$BATS_TEST_TMPDIR/bin:$PATH" TOOLS_DIR="$TOOLS" AGENTS_SKILLS_DIR="$SOURCE" \
    CLAUDE_AGENTS_DIR="${CLAUDE_AGENTS_DIR:-}" \
    AGENT_ENV_CONFIG_DIR="$BATS_TEST_TMPDIR/config" SKIP_AGENT_SETUP=true \
    bash -c 'cd "$1" && source "$2"' _ "$BATS_TEST_TMPDIR/checkout" "$TOOLS/setup-shared-shell.sh"
}

# Plants a skill installed by another source, or by an earlier install.
plant() {
  mkdir -p "$TARGET/$1"
  echo "$1" >"$TARGET/$1/SKILL.md"
}

# Deletes the dropped skill from the repo and lists it as retired.
retire_dropped() {
  mv "$SOURCE/dropped" "$BATS_TEST_TMPDIR/dropped-from-repo"
  echo dropped >>"$SOURCE/retired"
}

@test "a skill retired from the repo is removed on the next entry" {
  enter_shell
  [ -f "$TARGET/dropped/SKILL.md" ]
  retire_dropped
  chmod 0555 "$TARGET/kept" "$TARGET/dropped"
  enter_shell
  [ ! -e "$TARGET/dropped" ]
  [ -f "$TARGET/kept/SKILL.md" ]
}

@test "skills from other sources are left untouched" {
  plant other
  plant mojo-create-pull-request
  enter_shell
  retire_dropped
  enter_shell
  [ -f "$TARGET/other/SKILL.md" ]
}

@test "the stale fsm-era skills are removed when no manifest exists yet" {
  plant mojo-create-pull-request
  plant mojo-update-pull-request
  plant mojo-review-response
  plant other
  chmod 0555 "$TARGET/mojo-review-response"
  enter_shell
  [ ! -e "$TARGET/mojo-create-pull-request" ]
  [ ! -e "$TARGET/mojo-update-pull-request" ]
  [ ! -e "$TARGET/mojo-review-response" ]
  [ -f "$TARGET/other/SKILL.md" ]
  [ -f "$TARGET/kept/SKILL.md" ]
}

@test "a symlink in place of a dropped skill is left alone" {
  enter_shell
  retire_dropped
  rm -r "$TARGET/dropped"
  mkdir -p "$BATS_TEST_TMPDIR/own"
  echo own >"$BATS_TEST_TMPDIR/own/SKILL.md"
  chmod 0555 "$BATS_TEST_TMPDIR/own"
  ln -s "$BATS_TEST_TMPDIR/own" "$TARGET/dropped"
  enter_shell
  [ -L "$TARGET/dropped" ]
  [ "$(stat -c %a "$BATS_TEST_TMPDIR/own")" = 555 ]
  chmod u+w "$BATS_TEST_TMPDIR/own"
}

@test "a skill only another branch has survives entering this one" {
  mkdir "$SOURCE/newer"
  echo newer >"$SOURCE/newer/SKILL.md"
  enter_shell
  mv "$SOURCE/newer" "$BATS_TEST_TMPDIR/newer-branch-only"
  enter_shell
  [ -f "$TARGET/newer/SKILL.md" ]
  retire_dropped
  enter_shell
  [ ! -e "$TARGET/dropped" ]
  [ -f "$TARGET/newer/SKILL.md" ]
}

@test "every skill deleted from the repo is listed as retired" {
  repo="$TOOLS/.."
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || skip "not a git checkout"
  while read -r skill_name; do
    [ -d "$repo/agents/skills/$skill_name" ] && continue
    grep -qx "$skill_name" "$repo/agents/skills/retired" || {
      echo "$skill_name left agents/skills but is not in agents/skills/retired"
      return 1
    }
  done < <(git -C "$repo" log --no-renames --diff-filter=D --format= --name-only -- agents/skills |
    awk -F/ 'NF > 3 { print $3 }' | sort -u)
}

@test "a same-named skill from another source is set aside, not merged into" {
  : >"$TARGET/.llm-tools-installed"
  plant kept
  echo theirs >"$TARGET/kept/extra"
  enter_shell
  [ -f "$TARGET/kept/SKILL.md" ]
  [ ! -e "$TARGET/kept/extra" ]
  [ -f "$TEST_HOME/.agents/.llm-tools-displaced/kept/extra" ]
}

@test "removing a retired skill returns the other source's copy" {
  : >"$TARGET/.llm-tools-installed"
  plant dropped
  echo theirs >"$TARGET/dropped/extra"
  enter_shell
  [ ! -e "$TARGET/dropped/extra" ]
  retire_dropped
  enter_shell
  [ -f "$TARGET/dropped/extra" ]
  [ ! -e "$TEST_HOME/.agents/.llm-tools-displaced/dropped" ]
}

@test "a symlink at a repo skill's name is set aside, not written through" {
  mkdir -p "$BATS_TEST_TMPDIR/own"
  echo own >"$BATS_TEST_TMPDIR/own/SKILL.md"
  ln -s "$BATS_TEST_TMPDIR/own" "$TARGET/kept"
  enter_shell
  [ "$(cat "$BATS_TEST_TMPDIR/own/SKILL.md")" = own ]
  [ ! -L "$TARGET/kept" ]
  [ -L "$TEST_HOME/.agents/.llm-tools-displaced/kept" ]
}

@test "without a manifest, only mojo- skills are taken as this repo's" {
  mkdir "$SOURCE/mojo-kept"
  echo mojo-kept >"$SOURCE/mojo-kept/SKILL.md"
  plant mojo-kept
  plant kept
  enter_shell
  [ ! -e "$TEST_HOME/.agents/.llm-tools-displaced/mojo-kept" ]
  [ -f "$TEST_HOME/.agents/.llm-tools-displaced/kept/SKILL.md" ]
}

@test "the Claude Code shell installs the repo's role agents" {
  CLAUDE_AGENTS_DIR="$TOOLS/../agents/claude-code/agents" enter_shell
  cmp "$TOOLS/../agents/claude-code/agents/implementer.md" "$AGENTS_TARGET/implementer.md"
  cmp "$TOOLS/../agents/claude-code/agents/reviewer.md" "$AGENTS_TARGET/reviewer.md"
}

@test "shell entry without CLAUDE_AGENTS_DIR installs no agents" {
  enter_shell
  [ ! -e "$AGENTS_TARGET" ]
}

@test "an agent changed in the repo replaces its installed copy" {
  CLAUDE_AGENTS_DIR="$AGENTS_SOURCE" enter_shell
  chmod 0444 "$AGENTS_TARGET/kept.md"
  echo updated >"$AGENTS_SOURCE/kept.md"
  CLAUDE_AGENTS_DIR="$AGENTS_SOURCE" enter_shell
  [ "$(cat "$AGENTS_TARGET/kept.md")" = updated ]
}

@test "an agent retired from the repo is removed on the next entry" {
  CLAUDE_AGENTS_DIR="$AGENTS_SOURCE" enter_shell
  [ -f "$AGENTS_TARGET/dropped.md" ]
  rm "$AGENTS_SOURCE/dropped.md"
  echo dropped.md >>"$AGENTS_SOURCE/retired"
  chmod 0444 "$AGENTS_TARGET/dropped.md"
  CLAUDE_AGENTS_DIR="$AGENTS_SOURCE" enter_shell
  [ ! -e "$AGENTS_TARGET/dropped.md" ]
  [ -f "$AGENTS_TARGET/kept.md" ]
}

@test "a same-named agent from another source is set aside and returned" {
  mkdir -p "$AGENTS_TARGET"
  echo theirs >"$AGENTS_TARGET/dropped.md"
  echo theirs >"$AGENTS_TARGET/other.md"
  CLAUDE_AGENTS_DIR="$AGENTS_SOURCE" enter_shell
  [ "$(cat "$AGENTS_TARGET/dropped.md")" = dropped ]
  rm "$AGENTS_SOURCE/dropped.md"
  echo dropped.md >>"$AGENTS_SOURCE/retired"
  CLAUDE_AGENTS_DIR="$AGENTS_SOURCE" enter_shell
  [ "$(cat "$AGENTS_TARGET/dropped.md")" = theirs ]
  [ "$(cat "$AGENTS_TARGET/other.md")" = theirs ]
}

@test "every agent deleted from the repo is listed as retired" {
  repo="$TOOLS/.."
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || skip "not a git checkout"
  while read -r agent_file; do
    [ -f "$repo/agents/claude-code/agents/$agent_file" ] && continue
    grep -qx "$agent_file" "$repo/agents/claude-code/agents/retired" || {
      echo "$agent_file left agents/claude-code/agents but is not in its retired list"
      return 1
    }
  done < <(git -C "$repo" log --no-renames --diff-filter=D --format= --name-only -- 'agents/claude-code/agents/*.md' |
    awk -F/ '{ print $4 }' | sort -u)
}
