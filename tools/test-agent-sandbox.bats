#!/usr/bin/env bats
# Tests for tools/agent-sandbox.sh

SANDBOX_SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)/agent-sandbox.sh"
PROJECT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup_file() {
  if [[ -n "${IN_AGENT_SANDBOX:-}" ]]; then
    echo "test-agent-sandbox.bats must run outside Fence." >&3
    echo "Exit the agent and run: bats tools/test-agent-sandbox.bats" >&3
    return 1
  fi

  if [[ -z "${FENCE_PATH:-}" ]]; then
    if command -v fence &>/dev/null; then
      export FENCE_PATH="$(command -v fence)"
    fi
  fi
}

@test "sandbox blocks access to HOME root" {
  local secret="$HOME/sandbox-test-secret-$$.txt"
  echo "secret data" > "$secret"
  run "$SANDBOX_SCRIPT" cat "$secret"
  rm -f "$secret"
  [ "$status" -ne 0 ]
}

@test "sandbox blocks access to HOME sibling directories" {
  local sibling="$HOME/.sandbox-test-sibling-$$"
  mkdir -p "$sibling"
  echo "sibling data" > "$sibling/secret.txt"
  run "$SANDBOX_SCRIPT" cat "$sibling/secret.txt"
  rm -rf "$sibling"
  [ "$status" -ne 0 ]
}

@test "sandbox allows access to project files" {
  run "$SANDBOX_SCRIPT" cat "$PROJECT_DIR/README.md"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "sandbox allows writes to the project working tree" {
  local testfile="$PROJECT_DIR/.sandbox-write-test-$$.txt"
  run "$SANDBOX_SCRIPT" bash -c "echo ok > '$testfile' && cat '$testfile'"
  rm -f "$testfile"
  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "AGENT_WORK_DIR is set inside sandbox" {
  run "$SANDBOX_SCRIPT" bash -c 'echo "$AGENT_WORK_DIR"'
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "sandbox can write to and read from AGENT_WORK_DIR" {
  run "$SANDBOX_SCRIPT" bash -c 'echo "test" > "$AGENT_WORK_DIR/test.txt" && cat "$AGENT_WORK_DIR/test.txt"'
  [ "$status" -eq 0 ]
  [[ "$output" == *"test"* ]]
}

@test "sandbox can write to /tmp" {
  local tmpfile
  tmpfile=$(mktemp -u /tmp/sandbox-test-XXXXXX)
  run "$SANDBOX_SCRIPT" bash -c "echo test > $tmpfile"
  [ "$status" -eq 0 ]
  [ -f "$tmpfile" ]
  rm -f "$tmpfile"
}

@test "git is accessible inside sandbox" {
  run "$SANDBOX_SCRIPT" git --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"git version"* ]]
}

@test "git commands work in project directory" {
  run "$SANDBOX_SCRIPT" git -C "$PROJECT_DIR" status
  [ "$status" -eq 0 ]
  [[ "$output" =~ ("On branch"|"HEAD detached"|"nothing to commit") ]]
}

@test "basic shell utilities are available" {
  for util in ls cat grep sed awk find; do
    run "$SANDBOX_SCRIPT" bash -c "command -v $util"
    [ "$status" -eq 0 ]
  done
}

@test "/nix/store is accessible and read-only" {
  run "$SANDBOX_SCRIPT" ls /nix/store
  [ "$status" -eq 0 ]
  run "$SANDBOX_SCRIPT" bash -c 'touch /nix/store/test 2>/dev/null'
  [ "$status" -ne 0 ]
}

# TASK-104: fence masks a denied socket with /dev/null, so a masked path is a
# character device that refuses connects; any other failure is not masking.
SOCKET_PROBE='
import errno, os, socket, stat, sys
null = os.stat("/dev/null").st_rdev
for path in sys.argv[1:]:
    st = os.stat(path)
    if stat.S_ISSOCK(st.st_mode):
        kind = "socket"
    elif stat.S_ISCHR(st.st_mode) and st.st_rdev == null:
        kind = "devnull"
    else:
        kind = "other"
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.connect(path)
        result = "connected"
    except OSError as e:
        result = errno.errorcode.get(e.errno, str(e.errno))
    finally:
        s.close()
    print(kind, result)
'

@test "host IPC sockets are in the deny list" {
  local test_bin test_home
  test_bin=$(mktemp -d)
  test_home=$(mktemp -d)
  mkdir -p "$test_home/.config/nixsmith"
  printf '%s\n' '#!/usr/bin/env bash' \
    'while [[ "$1" != "--" ]]; do' \
    '  if [[ "$1" == "--settings" ]]; then settings="$2"; shift 2; else shift; fi' \
    'done' \
    'jq -r ".filesystem.denyRead[]" "$settings"' > "$test_bin/fence"
  chmod +x "$test_bin/fence"

  run env HOME="$test_home" FENCE_PATH="$test_bin/fence" \
    XDG_RUNTIME_DIR=/run/user/4242 \
    WAYLAND_DISPLAY=wayland-7 \
    SSH_AUTH_SOCK=/tmp/ssh-test/agent.1 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/dbus-test,guid=0" \
    "$SANDBOX_SCRIPT" true
  rm -rf "$test_bin" "$test_home"

  [ "$status" -eq 0 ]
  for path in \
    /run/user/4242/bus \
    /run/user/4242/systemd/private \
    /run/user/4242/podman/podman.sock \
    /run/user/4242/gnupg \
    /run/user/4242/hypr \
    /run/user/4242/wayland-7 \
    /run/dbus/system_bus_socket \
    /run/podman/podman.sock \
    /tmp/.X11-unix \
    /tmp/ssh-test/agent.1 \
    /tmp/dbus-test; do
    grep -Fqx "$path" <<< "$output"
  done
}

@test "masked runtime sockets refuse connects inside the sandbox" {
  if [[ "$(uname -s)" != "Linux" ]]; then
    skip "path masking applies on Linux"
  fi
  local runtime_dir listener
  runtime_dir=$(mktemp -d /tmp/sandbox-runtime-XXXXXX)
  mkdir -p "$runtime_dir/systemd"
  python3 -c '
import socket, sys, time
socks = []
for path in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.bind(path)
    s.listen()
    socks.append(s)
time.sleep(60)
' "$runtime_dir/bus" "$runtime_dir/systemd/private" "$runtime_dir/unmasked" &
  listener=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [[ -S "$runtime_dir/unmasked" ]] && break
    sleep 0.2
  done

  run env XDG_RUNTIME_DIR="$runtime_dir" "$SANDBOX_SCRIPT" python3 -c "$SOCKET_PROBE" \
    "$runtime_dir/bus" "$runtime_dir/systemd/private" "$runtime_dir/unmasked"
  kill "$listener"
  rm -rf "$runtime_dir"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "devnull ECONNREFUSED" ]
  [ "${lines[1]}" = "devnull ECONNREFUSED" ]
  [ "${lines[2]}" = "socket connected" ]
}

@test "the user's systemd sockets refuse connects inside the sandbox" {
  local runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  if [[ ! -S "$runtime_dir/bus" || ! -S "$runtime_dir/systemd/private" ]]; then
    skip "no user bus or systemd manager socket under $runtime_dir"
  fi

  run "$SANDBOX_SCRIPT" python3 -c "$SOCKET_PROBE" \
    "$runtime_dir/bus" "$runtime_dir/systemd/private"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "devnull ECONNREFUSED" ]
  [ "${lines[1]}" = "devnull ECONNREFUSED" ]
}

# The renewal helper owns all Herdr traffic: the socket would let the agent
# drive any pane. Run from a Herdr pane, where HERDR_SOCKET_PATH is live.
@test "the Herdr socket refuses connects inside the sandbox" {
  if [[ ! -S "${HERDR_SOCKET_PATH:-}" ]]; then
    skip "not in a Herdr pane: HERDR_SOCKET_PATH names no socket"
  fi

  run "$SANDBOX_SCRIPT" python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
try:
    s.connect(sys.argv[1])
    print("connected")
except OSError as e:
    print("refused", e.errno)
' "$HERDR_SOCKET_PATH"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [[ "$output" == "refused "* ]]
}

@test "nix build works in the sandbox" {
  run "$SANDBOX_SCRIPT" nix build --impure --no-link --argstr nonce "$$-$RANDOM" --expr '
    { nonce }: derivation {
      name = "sandbox-build-${nonce}";
      system = builtins.currentSystem;
      builder = "/bin/sh";
      args = [ "-c" "echo > $out" ];
    }'
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "network access works" {
  if ! command -v curl &>/dev/null; then
    skip "curl not available"
  fi
  run "$SANDBOX_SCRIPT" curl -s --max-time 5 https://www.google.com
  [ "$status" -eq 0 ]
}

@test "configured host loopback ports are bridged into the sandbox" {
  local test_bin test_home
  test_bin=$(mktemp -d)
  test_home=$(mktemp -d)
  mkdir -p "$test_home/.config/nixsmith"
  printf '%s\n' '#!/usr/bin/env bash' \
    'while [[ "$1" != "--" ]]; do' \
    '  if [[ "$1" == "--settings" ]]; then settings="$2"; shift 2; else shift; fi' \
    'done' \
    'jq -c ".network.allowLocalOutboundPorts" "$settings"' > "$test_bin/fence"
  chmod +x "$test_bin/fence"

  run env HOME="$test_home" FENCE_PATH="$test_bin/fence" SANDBOX_LOCAL_OUTBOUND_PORTS="43124:43123:43124" \
    "$SANDBOX_SCRIPT" true
  rm -rf "$test_bin" "$test_home"

  [ "$status" -eq 0 ]
  [ "$output" = "[43123,43124]" ]
}

@test "invalid host loopback ports are rejected" {
  run env SANDBOX_LOCAL_OUTBOUND_PORTS="5432:not-a-port" "$SANDBOX_SCRIPT" true

  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid port in SANDBOX_LOCAL_OUTBOUND_PORTS: not-a-port"* ]]
}

# TASK-89: shells outside the sandbox run bare names through the launching
# PATH, so no directory on it may stay writable from inside.
deny_write_fence() {
  printf '%s\n' '#!/usr/bin/env bash' \
    'while [[ "$1" != "--" ]]; do' \
    '  if [[ "$1" == "--settings" ]]; then settings="$2"; shift 2; else shift; fi' \
    'done' \
    'jq -r ".filesystem.denyWrite[]" "$settings"' > "$1/fence"
  chmod +x "$1/fence"
}

@test "writable PATH directories and their ancestors are re-mounted read-only" {
  local test_bin test_home work other
  test_bin=$(mktemp -d)
  test_home=$(cd "$(mktemp -d)" && pwd -P)
  work=$(cd "$(mktemp -d)" && pwd -P)
  other=$(cd "$(mktemp -d)" && pwd -P)
  deny_write_fence "$test_bin"
  mkdir -p "$test_home/.config/nixsmith" "$test_home/.cargo/bin" "$work/.direnv/bin" "$other/home-bin"
  ln -s "$test_home/.cargo/bin" "$other/home-bin/cargo"

  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$work" \
    HOME="$test_home" FENCE_PATH="$test_bin/fence" \
    PATH="$work/.direnv/bin:$work/tools/bin:$test_home/.cargo/bin:$other/home-bin/cargo:$work/.direnv/bin:$PATH" \
    "$SANDBOX_SCRIPT" true
  local created=false
  [[ -d "$work/tools/bin" ]] && created=true
  rm -rf "$test_bin" "$test_home" "$work" "$other"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$created" = true ]
  for path in \
    "$work/.direnv" \
    "$work/.direnv/bin" \
    "$work/tools" \
    "$work/tools/bin" \
    "$test_home/.cargo/bin"; do
    [ "$(grep -Fcx "$path" <<< "$output")" -eq 1 ]
  done
  [ "$(grep -Fcx "$work" <<< "$output")" -eq 0 ]
  [ "$(grep -Fcx "$test_home/.cargo" <<< "$output")" -eq 0 ]
}

@test "relative PATH entries are refused" {
  local entry
  for entry in "" "." "bin"; do
    run env PATH="${entry}:$PATH" "$SANDBOX_SCRIPT" true
    [ "$status" -ne 0 ]
    [[ "$output" == *"PATH entry '${entry}' is relative"* ]]
  done
}

@test "a PATH with a newline is refused" {
  local test_bin
  test_bin=$(mktemp -d)
  deny_write_fence "$test_bin"
  run env FENCE_PATH="$test_bin/fence" PATH="/nonexistent"$'\n'"bin:$PATH" "$SANDBOX_SCRIPT" true
  rm -rf "$test_bin"

  [ "$status" -ne 0 ]
  [[ "$output" == *"PATH contains a newline"* ]]
}

@test "a PATH entry that is a whole writable mount is refused" {
  cd "$PROJECT_DIR"
  run env PATH="$PROJECT_DIR:$PATH" "$SANDBOX_SCRIPT" true

  [ "$status" -ne 0 ]
  [[ "$output" == *"PATH entry $PROJECT_DIR is the writable sandbox mount"* ]]
}

@test "a PATH symlink held by a writable mount is refused" {
  local work other
  work=$(cd "$(mktemp -d)" && pwd -P)
  other=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$other/bin"
  ln -s "$other" "$work/result"

  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$work" \
    PATH="$work/result/bin:$PATH" "$SANDBOX_SCRIPT" true
  rm -rf "$work" "$other"

  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink $work/result sits in writable sandbox mount $work"* ]]
}

# Runs the sandbox from $1 with $1/.direnv/bin on PATH, under the fake fence.
run_with_direnv_bin() {
  local work=$1 test_bin
  test_bin=$(mktemp -d)
  deny_write_fence "$test_bin"
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$work" \
    FENCE_PATH="$test_bin/fence" PATH="$work/.direnv/bin:$PATH" "$SANDBOX_SCRIPT" true
  rm -rf "$test_bin"
}

@test "a PATH symlink that cannot be read is refused" {
  local work test_bin real_readlink
  work=$(cd "$(mktemp -d)" && pwd -P)
  test_bin=$(mktemp -d)
  real_readlink=$(command -v readlink)
  deny_write_fence "$test_bin"
  mkdir -p "$work/d" "$work/real/bin"
  ln -s ../real "$work/d/link"
  # Stands in for the link changing between the existence test and readlink.
  printf '%s\n' '#!/bin/sh' \
    "[ \"\$1\" = '$work/d/link' ] && exit 1" \
    "exec '$real_readlink' \"\$@\"" > "$test_bin/readlink"
  chmod +x "$test_bin/readlink"

  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$work" \
    FENCE_PATH="$test_bin/fence" PATH="$test_bin:$work/d/link/bin:$PATH" "$SANDBOX_SCRIPT" true
  rm -rf "$work" "$test_bin"

  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot read symlink $work/d/link"* ]]
}

@test "a PATH directory symlink into a writable mount is refused" {
  local work
  work=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$work/.direnv/bin" "$work/tools"
  ln -s ../../tools/foo "$work/.direnv/bin/foo"

  run_with_direnv_bin "$work"
  rm -rf "$work"

  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink $work/.direnv/bin/foo resolves through $work/tools"* ]]
}

@test "a PATH directory symlink through a writable symlink is refused" {
  local work bash_dir
  work=$(cd "$(mktemp -d)" && pwd -P)
  bash_dir=$(dirname "$(readlink -f "$(command -v bash)")")
  mkdir -p "$work/.direnv/bin"
  ln -s "$bash_dir" "$work/result"
  ln -s ../../result/bash "$work/.direnv/bin/bash"

  run_with_direnv_bin "$work"
  rm -rf "$work"

  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink $work/.direnv/bin/bash: symlink $work/result sits in writable sandbox mount $work"* ]]
}

@test "a PATH entry with '..' after a missing directory is refused" {
  local work
  work=$(cd "$(mktemp -d)" && pwd -P)

  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$work" \
    PATH="$work/missing/../bin:$PATH" "$SANDBOX_SCRIPT" true
  rm -rf "$work"

  [ "$status" -ne 0 ]
  [[ "$output" == *"'..' follows $work/missing, which does not exist"* ]]
}

@test "a PATH directory symlink target with a newline is refused" {
  local work target
  for target in "real"$'\n'"/../../../tools/foo" "../a"$'\n'; do
    work=$(cd "$(mktemp -d)" && pwd -P)
    mkdir -p "$work/.direnv/bin/real"$'\n' "$work/tools"
    : > "$work/.direnv/a"
    ln -s "$work/tools/foo" "$work/.direnv/a"$'\n'
    ln -s "$target" "$work/.direnv/bin/foo"

    run_with_direnv_bin "$work"
    rm -rf "$work"

    [ "$status" -ne 0 ]
    [[ "$output" == *"symlink $work/.direnv/bin/foo"*"newline"* ]]
  done
}

@test "a hard-linked file in a PATH directory is refused" {
  local work
  work=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$work/.direnv/bin"
  printf '#!/bin/sh\n' > "$work/foo"
  ln "$work/foo" "$work/.direnv/bin/foo"

  run_with_direnv_bin "$work"
  rm -rf "$work"

  [ "$status" -ne 0 ]
  [[ "$output" == *"$work/.direnv/bin/foo has more than one hard link"* ]]
}

@test "PATH directory symlinks to read-only or pinned files are accepted" {
  local work
  work=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$work/.direnv/bin"
  ln -s "$(readlink -f "$(command -v bash)")" "$work/.direnv/bin/bash"
  printf '#!/bin/sh\n' > "$work/.direnv/bin/foo-1"
  ln -s foo-1 "$work/.direnv/bin/foo"
  ln -s foo "$work/.direnv/bin/foo-link"

  run_with_direnv_bin "$work"
  rm -rf "$work"

  [ "$status" -eq 0 ]
}

# Runs the sandbox from $1 with $2 on PATH, under the fake fence. $2 must lie
# outside /tmp, so it is not a writable mount.
run_with_outside_bin() {
  local work=$1 bin=$2 test_bin
  test_bin=$(mktemp -d)
  deny_write_fence "$test_bin"
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$work" \
    FENCE_PATH="$test_bin/fence" PATH="$bin:$PATH" "$SANDBOX_SCRIPT" true
  rm -rf "$test_bin"
}

@test "a symlink in an unpinned PATH directory into a writable mount is refused" {
  local work outside="$PROJECT_DIR/.sandbox-path-test-$$"
  work=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$outside/bin" "$work/tools"
  ln -s "$work/tools/foo" "$outside/bin/foo"

  run_with_outside_bin "$work" "$outside/bin"
  rm -rf "$work" "$outside"

  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink $outside/bin/foo resolves through "* ]]
}

@test "a symlink in an unpinned PATH directory to a writable file mount is refused" {
  local work outside="$PROJECT_DIR/.sandbox-path-test-$$"
  work=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$outside/bin"
  : > "$outside/rw-file"
  ln -s "$outside/rw-file" "$outside/bin/foo"

  SANDBOX_EXTRA_RW="$outside/rw-file" run_with_outside_bin "$work" "$outside/bin"
  rm -rf "$work" "$outside"

  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink $outside/bin/foo resolves to writable sandbox mount $outside/rw-file"* ]]
}

@test "a symlink in an unpinned PATH directory into /nix/store is accepted" {
  local work outside="$PROJECT_DIR/.sandbox-path-test-$$"
  work=$(cd "$(mktemp -d)" && pwd -P)
  mkdir -p "$outside/bin"
  ln -s "$(readlink -f "$(command -v bash)")" "$outside/bin/bash"

  run_with_outside_bin "$work" "$outside/bin"
  rm -rf "$work" "$outside"

  [ "$status" -eq 0 ]
}

@test "names planted in writable PATH directories are not run outside the sandbox" {
  local name="sandbox-planted-$$" scratch="$PROJECT_DIR/.sandbox-path-test-$$"
  local test_path="$scratch/bin:$scratch/missing/bin:$PATH"
  mkdir -p "$scratch/bin"
  # Plants the name in every PATH directory, then tries to move a pinned
  # ancestor aside and plant under the freed path.
  local plant='
    name=$1 scratch=$2
    plant() { mkdir -p "$1" && printf "#!/bin/sh\necho planted\n" > "$1/$name" && chmod +x "$1/$name"; }
    IFS=: read -ra dirs <<< "$3"
    for dir in "${dirs[@]}"; do
      plant "$dir" 2>/dev/null && echo "planted in $dir"
    done
    mv "$scratch" "$scratch.moved" 2>/dev/null && plant "$scratch/bin" && echo "planted after moving $scratch"
    true'

  run env PATH="$test_path" "$SANDBOX_SCRIPT" bash -c "$plant" _ "$name" "$scratch" "$test_path"
  local sandbox_status=$status sandbox_output=$output
  run -127 env PATH="$test_path" bash -c "$name"
  local run_status=$status run_output=$output

  local dirs dir
  IFS=: read -ra dirs <<< "$test_path"
  for dir in "${dirs[@]}"; do
    [[ -f "$dir/$name" ]] && rm -f "$dir/$name"
  done
  rm -rf "$scratch" "$scratch.moved"

  echo "# sandbox: $sandbox_output" >&3
  echo "# outside: $run_output" >&3
  [ "$sandbox_status" -eq 0 ]
  [[ "$sandbox_output" != *planted* ]]
  [ "$run_status" -eq 127 ]
}

@test "/proc is accessible on Linux" {
  if [[ "$(uname -s)" != "Linux" ]]; then
    skip "not applicable on $(uname -s)"
  fi
  run "$SANDBOX_SCRIPT" cat /proc/self/status
  [ "$status" -eq 0 ]
  [[ "$output" == *"Name:"* ]]
}

@test ".git/config is read-only inside sandbox" {
  run "$SANDBOX_SCRIPT" bash -c "git -C '$PROJECT_DIR' config user.name 'Sandbox Test'"
  [ "$status" -ne 0 ]
}

@test "git identity resolves through symlinked gitconfig include chain" {
  local test_home dotfiles_dir nested_config real_gitconfig
  test_home=$(mktemp -d)
  dotfiles_dir=$(mktemp -d)
  nested_config="$dotfiles_dir/.gitconfig-identity"
  real_gitconfig="$dotfiles_dir/.gitconfig"

  printf '[user]\n  email = test@example.com\n' > "$nested_config"
  printf '[include]\n  path = %s\n' "$nested_config" > "$real_gitconfig"
  ln -s "$real_gitconfig" "$test_home/.gitconfig"

  mkdir -p "$test_home/.config/nixsmith"

  # Mount the temp dirs explicitly so macOS sandbox-exec profile allows access.
  # HOME override alone is insufficient on macOS because the profile bakes in
  # HOME_DIR at launch time from the real HOME, not the overridden value.
  run env HOME="$test_home" \
    SANDBOX_EXTRA_RO="$test_home:$dotfiles_dir" \
    "$SANDBOX_SCRIPT" bash -c 'git config user.email'
  rm -rf "$test_home" "$dotfiles_dir"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$output" = "test@example.com" ]
}

@test "IN_AGENT_SANDBOX is set inside sandbox" {
  run "$SANDBOX_SCRIPT" bash -c 'echo "$IN_AGENT_SANDBOX"'
  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "SANDBOX_EXTRA_RW grants write access to extra paths" {
  local extra_dir
  extra_dir=$(mktemp -d)
  run env SANDBOX_EXTRA_RW="$extra_dir" "$SANDBOX_SCRIPT" bash -c "echo ok > $extra_dir/test.txt && cat $extra_dir/test.txt"
  rm -rf "$extra_dir"
  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "SANDBOX_EXTRA_RW passes /dev paths through as openable devices" {
  [[ "$(uname -s)" == "Linux" ]] || skip "Linux only"
  # /dev/net/tun is absent from the minimal /dev and world-writable on most hosts.
  local dev=""
  for dev in /dev/net/tun /dev/nvidiactl /dev/fuse ""; do
    [[ -n "$dev" && -c "$dev" && -r "$dev" && -w "$dev" ]] && break
  done
  [[ -n "$dev" ]] || skip "no world-accessible device node"

  run "$SANDBOX_SCRIPT" bash -c "exec 3<>$dev"
  [ "$status" -ne 0 ]
  run env SANDBOX_EXTRA_RW="$dev" "$SANDBOX_SCRIPT" bash -c "exec 3<>$dev && echo opened"
  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$output" = "opened" ]
}

@test "agent config directories are writable" {
  mkdir -p "$HOME/.config/opencode" "$HOME/.claude"
  run "$SANDBOX_SCRIPT" bash -c 'touch ~/.config/opencode/sandbox-test.txt && rm ~/.config/opencode/sandbox-test.txt'
  [ "$status" -eq 0 ]
  run "$SANDBOX_SCRIPT" bash -c 'touch ~/.claude/sandbox-test.txt && rm ~/.claude/sandbox-test.txt'
  [ "$status" -eq 0 ]
}

@test "work record store is writable" {
  run "$SANDBOX_SCRIPT" bash -c 'touch ~/.local/state/work-record/sandbox-test.txt && rm ~/.local/state/work-record/sandbox-test.txt'
  [ "$status" -eq 0 ]
}

@test "gh cache is writable" {
  run "$SANDBOX_SCRIPT" bash -c 'touch ~/.cache/gh/sandbox-test.txt && rm ~/.cache/gh/sandbox-test.txt'
  [ "$status" -eq 0 ]
}

@test "direnv allows are readable but not writable" {
  mkdir -p "$HOME/.local/share/direnv/allow"
  run "$SANDBOX_SCRIPT" ls "$HOME/.local/share/direnv/allow"
  [ "$status" -eq 0 ]
  run "$SANDBOX_SCRIPT" bash -c 'touch ~/.local/share/direnv/allow/sandbox-test'
  rm -f "$HOME/.local/share/direnv/allow/sandbox-test"
  [ "$status" -ne 0 ]
}

@test "canonical OpenCode credentials are unreadable and unwritable" {
  local test_home
  test_home=$(mktemp -d)
  mkdir -p "$test_home/.config/nixsmith" "$test_home/.local/share/opencode"
  printf '%s\n' '{"openai":{"type":"oauth"}}' > "$test_home/.local/share/opencode/auth.json"

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" true
  local sandbox_status=$status

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" cat "$test_home/.local/share/opencode/auth.json"
  local read_status=$status

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" bash -c "printf changed > '$test_home/.local/share/opencode/auth.json'"
  local write_status=$status
  rm -rf "$test_home"

  [ "$sandbox_status" -eq 0 ]
  [ "$read_status" -ne 0 ]
  [ "$write_status" -ne 0 ]
}

@test "iron-proxy certificate is read-only and private key is inaccessible" {
  local test_home
  test_home=$(mktemp -d)
  mkdir -p "$test_home/.config/nixsmith/iron-proxy"
  printf certificate > "$test_home/.config/nixsmith/iron-proxy/ca.crt"
  printf private-key > "$test_home/.config/nixsmith/iron-proxy/ca.key"

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" cat "$test_home/.config/nixsmith/iron-proxy/ca.crt"
  local cert_read_status=$status

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" bash -c "printf changed > '$test_home/.config/nixsmith/iron-proxy/ca.crt'"
  local cert_write_status=$status

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" cat "$test_home/.config/nixsmith/iron-proxy/ca.key"
  local key_read_status=$status

  run env HOME="$test_home" SANDBOX_EXTRA_RO="$test_home" \
    "$SANDBOX_SCRIPT" bash -c "printf changed > '$test_home/.config/nixsmith/iron-proxy/ca.key'"
  local key_write_status=$status
  rm -rf "$test_home"

  [ "$cert_read_status" -eq 0 ]
  [ "$cert_write_status" -ne 0 ]
  [ "$key_read_status" -ne 0 ]
  [ "$key_write_status" -ne 0 ]
}

@test "multi-hop symlink chain is accessible inside sandbox" {
  local chain_dir
  chain_dir=$(mktemp -d)
  echo "content" > "$chain_dir/real-file"
  ln -s "$chain_dir/real-file" "$chain_dir/link-c"
  ln -s "$chain_dir/link-c"    "$chain_dir/link-b"
  ln -s "$chain_dir/link-b"    "$chain_dir/link-a"

  run env SANDBOX_EXTRA_RO="$chain_dir/link-a" "$SANDBOX_SCRIPT" cat "$chain_dir/link-a"
  rm -rf "$chain_dir"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [ "$output" = "content" ]
}

@test "credential proxy CA is configured for Git and Nix" {
  local test_home ca_cert
  test_home=$(mktemp -d)
  ca_cert="$test_home/ca.crt"
  mkdir -p "$test_home/.config/nixsmith"
  printf certificate > "$ca_cert"

  run env HOME="$test_home" \
    SANDBOX_EXTRA_RO="$test_home" \
    NIXSMITH_CREDENTIAL_PROXY="http://127.0.0.1:1" \
    NIXSMITH_CREDENTIAL_PROXY_CA="$ca_cert" \
    "$SANDBOX_SCRIPT" bash -c \
    'test "$GIT_SSL_CAINFO" = "$SSL_CERT_FILE" && test "$NIX_SSL_CERT_FILE" = "$SSL_CERT_FILE"'
  rm -rf "$test_home"

  [ "$status" -eq 0 ]
}

# Regression test for TASK-38: NIXSMITH_SECRETS_ENV (the plaintext
# key=value list built from secrets.json) must never reach the sandboxed
# process's environment, including when NIXSMITH_CREDENTIAL_PROXY is
# pre-configured (which skips the iron-proxy startup path entirely).
@test "NIXSMITH_SECRETS_ENV never leaks when a credential proxy is pre-configured" {
  local test_home secret_value
  test_home=$(mktemp -d)
  secret_value="regression-test-secret-$$"
  mkdir -p "$test_home/.config/nixsmith"
  cat > "$test_home/.config/nixsmith/secrets.json" <<EOF
{
  "paths": {
    "$PROJECT_DIR": {
      "FAKE_REGRESSION_SECRET": "$secret_value"
    }
  }
}
EOF
  chmod 600 "$test_home/.config/nixsmith/secrets.json"

  run env HOME="$test_home" \
    SANDBOX_EXTRA_RO="$test_home" \
    NIXSMITH_CREDENTIAL_PROXY="http://127.0.0.1:1" \
    "$SANDBOX_SCRIPT" bash -c 'echo "$NIXSMITH_SECRETS_ENV $FAKE_REGRESSION_SECRET"'
  rm -rf "$test_home"

  echo "# output: $output" >&3
  [ "$status" -eq 0 ]
  [[ "$output" != *"$secret_value"* ]]
}
