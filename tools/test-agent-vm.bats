#!/usr/bin/env bats
# Boots real VMs, so it needs Nix, KVM (or macOS) and network access, and must
# run outside the sandbox. Secrets are fake; postman-echo.com and httpbin.org
# return the headers they receive.

setup_file() {
  [[ -z "${IN_AGENT_SANDBOX:-}" ]] || { echo "run outside the sandbox" >&3; return 1; }
  repo="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  AGENT_VM="$(nix build --no-link --print-out-paths "$repo#agent-vm")/bin/agent-vm"
  TEST_HOME=$(mktemp -d /tmp/avm-test-XXXX)
  TEST_REPO="$TEST_HOME/src/project"
  export AGENT_VM TEST_HOME TEST_REPO

  mkdir -p "$TEST_REPO/.direnv/bin" "$TEST_HOME/.config/nixsmith" "$TEST_HOME/.claude"
  git -C "$TEST_REPO" init -q
  git -C "$TEST_REPO" remote add origin https://github.com/example/project.git
  echo '{"claudeAiOauth":{"accessToken":"real-claude","expiresAt":9999999999000}}' \
    >"$TEST_HOME/.claude/.credentials.json"
  echo outside >"$TEST_HOME/outside"
  write_secrets '{"GH_TOKEN": "real-gh", "JIRA_TOKEN": "real-jira",
    "_secretHosts": {"JIRA_TOKEN": ["postman-echo.com"]}}'
  # The first run downloads the image.
  vm true
}

teardown_file() {
  rm -rf "$TEST_HOME"
}

write_secrets() {
  jq -n --argjson scope "$1" '{repos: {"github.com/example": $scope}}' \
    >"$TEST_HOME/.config/nixsmith/secrets.json"
}

vm() {
  (cd "$TEST_REPO" && HOME="$TEST_HOME" PATH="$TEST_REPO/.direnv/bin:$PATH" \
    TMPDIR="$BATS_RUN_TMPDIR" AGENT_VM_DOCKER_DISK=4G "$AGENT_VM" "$@" </dev/null)
}

@test "the command's exit status is returned" {
  run vm sh -c 'exit 7'
  [ "$status" -eq 7 ]
}

@test "the project is writable at its host path and the rest of home is absent" {
  run vm bash -c 'pwd; git status --short >/dev/null && echo ok >from-vm; ls "$HOME/outside" /nix/store/x'
  [[ "$output" == *"$TEST_REPO"* ]]
  [[ "$output" == *"$TEST_HOME/outside"*"No such file"* ]]
  [ "$(cat "$TEST_REPO/from-vm")" = ok ]
}

@test "named time zones work and local time matches the host" {
  run vm bash -c 'TZ=Asia/Tokyo date +%Z; date +%z; readlink -f /usr/share/zoneinfo/UTC'
  [ "${lines[0]}" = JST ]
  [ "${lines[1]}" = "$(date +%z)" ]
  [[ "${lines[2]}" == /nix/store/* ]]
}

@test "programs run from /dev/shm" {
  run vm bash -c 'printf "#!/bin/sh\necho ran\n" >/dev/shm/x; chmod +x /dev/shm/x; /dev/shm/x'
  [ "$output" = ran ]
}

@test "Nix builds on the host's store without changing it" {
  local name="avm-test-$RANDOM$RANDOM"
  # shellcheck disable=SC2016
  run vm bash -c '
    nix path-info "$(realpath "$(command -v bash)" | cut -d/ -f1-4)" >/dev/null && echo host-path-known
    nix build --impure --no-link --print-out-paths --expr "derivation {
      name = \"$0\"; system = builtins.currentSystem; builder = \"/bin/sh\";
      args = [ \"-c\" \"echo from-vm > \$out\" ]; }"
    cat /nix/store/*-"$0"' "$name"
  [[ "$output" == *host-path-known* ]]
  [[ "$output" == *from-vm* ]]
  ! compgen -G "/nix/store/*-$name*"
}

@test "root in the VM cannot write the host's Nix store" {
  local name="avm-test-$RANDOM$RANDOM"
  run vm bash -c '
    PATH=/usr/bin:/bin:/sbin:$PATH
    echo layer >"/nix/store/$0" && echo layer-writable
    mkdir /tmp/store && mount -t virtiofs "$(awk "\$2 == \"/nix/store\" && \$3 == \"virtiofs\" {print \$1}" /proc/mounts)" /tmp/store
    ls /tmp/store | grep -q -- -bash && echo host-store-mounted
    echo bad >"/tmp/store/$0"' "$name"
  [[ "$output" == *layer-writable* ]]
  [[ "$output" == *host-store-mounted* ]]
  [ ! -e "/nix/store/$name" ]
}

@test "the VM holds no real secrets" {
  run vm bash -c 'env; cat ~/.claude/.credentials.json; umount ~/.claude; cat ~/.claude/.credentials.json; ls -d ~/.config/nixsmith'
  [[ "$output" == *"GH_TOKEN=proxy-GH_TOKEN-"* ]]
  [[ "$output" != *real-* ]]
  [[ "$output" == *".config/nixsmith': No such file"* ]]
}

@test "a secret reaches its own host and no other" {
  run vm bash -c '
    curl -s --retry 2 -u "me:$JIRA_TOKEN" https://postman-echo.com/get | jq -r .headers.authorization | cut -d" " -f2 | base64 -d; echo
    curl -s --retry 2 -H "Authorization: Bearer $JIRA_TOKEN" https://httpbin.org/get | jq -r .headers.Authorization
    curl -s --retry 2 -H "Authorization: Bearer $GH_TOKEN" https://postman-echo.com/get | jq -r .headers.authorization
    curl -s --retry 2 -d "$JIRA_TOKEN" https://postman-echo.com/post | jq -r ".form | keys[0]"'
  [ "${lines[0]}" = "me:real-jira" ]
  [[ "${lines[1]}" == "Bearer proxy-JIRA_TOKEN-"* ]]
  [[ "${lines[2]}" == "Bearer proxy-GH_TOKEN-"* ]]
  [[ "${lines[3]}" == "proxy-JIRA_TOKEN-"* ]]
}

@test "a secret without allowed hosts refuses to launch" {
  cp "$TEST_HOME/.config/nixsmith/secrets.json" "$BATS_TEST_TMPDIR/saved"
  write_secrets '{"OTHER_TOKEN": "real-other"}'
  run vm true
  cp "$BATS_TEST_TMPDIR/saved" "$TEST_HOME/.config/nixsmith/secrets.json"
  [ "$status" -ne 0 ]
  [[ "$output" == *"OTHER_TOKEN has no allowed hosts"* ]]
}

@test "root in the VM cannot change files the host runs" {
  local before
  before=$(cat "$TEST_REPO/.git/config")
  run vm bash -c '
    echo bad >>.git/config; echo bad >.git/hooks/pre-commit; echo bad >.direnv/bin/ls
    mv .git .git-moved; mv .direnv .direnv-moved; rm -rf .git/hooks .direnv/bin
    for _ in {1..60}; do docker info >/dev/null 2>&1 && break; sleep 0.5; done
    docker run --rm --privileged -v "$PWD:/p" alpine sh -c "echo bad >>/p/.git/config; echo bad >/p/.git/hooks/x; echo container-ran"'
  [[ "$output" == *container-ran* ]]
  [ "$(cat "$TEST_REPO/.git/config")" = "$before" ]
  [ -d "$TEST_REPO/.git/hooks" ] && [ -d "$TEST_REPO/.direnv/bin" ]
  ! grep -rq '^bad$' "$TEST_REPO/.git/hooks" "$TEST_REPO/.direnv"
}

@test "a linked worktree commits but cannot be pointed at another repository" {
  local worktree="$TEST_HOME/src/linked" git_dir pointer common
  git -C "$TEST_REPO" -c user.name=a -c user.email=a@b commit -q --allow-empty -m base
  git -C "$TEST_REPO" worktree add -q -b linked "$worktree"
  git_dir=$(git -C "$worktree" rev-parse --absolute-git-dir)
  pointer=$(cat "$worktree/.git")
  common=$(cat "$git_dir/commondir")
  TEST_REPO="$worktree" run vm bash -c '
    git_dir=$(git rev-parse --absolute-git-dir)
    git switch -q -c from-vm
    git -c user.name=a -c user.email=a@b commit -q --allow-empty -m from-vm && echo committed
    echo bad >.git; rm -f .git; mv .git moved
    echo bad >"$git_dir/commondir"; rm -f "$git_dir/commondir"; mv "$git_dir" "$git_dir-moved"'
  [[ "$output" == *committed* ]]
  [ "$(git -C "$worktree" log -1 --format=%s from-vm)" = from-vm ]
  [ "$(cat "$worktree/.git")" = "$pointer" ]
  [ "$(cat "$git_dir/commondir")" = "$common" ]
}

@test "host services are unreachable" {
  run vm curl -s -m 5 http://host.microsandbox.internal:22
  [ "$status" -ne 0 ]
  run vm curl -s -m 5 --noproxy '*' http://127.0.0.1:22
  [ "$status" -ne 0 ]
}

@test "containers publish random ports and images persist" {
  run vm bash -c '
    for _ in {1..60}; do docker info >/dev/null 2>&1 && break; sleep 0.5; done
    docker run -d --name web -p 127.0.0.1::80 nginx:alpine >/dev/null
    for _ in {1..20}; do curl -s "http://$(docker port web 80)" | grep "<title>" && break; sleep 0.5; done'
  [[ "$output" == *"Welcome to nginx"* ]]
  run vm bash -c 'for _ in {1..60}; do docker info >/dev/null 2>&1 && break; sleep 0.5; done; docker images --format "{{.Repository}}"'
  [[ "$output" == *nginx* ]]
}

@test "Claude Code starts and reaches the API through the proxy" {
  run vm claude --version
  [ "$status" -eq 0 ]
  # The fake token is rejected by the API, not by the network or TLS.
  run vm claude -p hello
  echo "$output"
  [[ "$output" == *401* || "$output" == *[Aa]uthenticat* ]]
}
