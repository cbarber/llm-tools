#!/usr/bin/env bash
# Agent VM launcher
#
# Usage: agent-vm <command> [args...]
#
# Runs the command in a Linux microVM with its own Docker daemon. The VM holds
# placeholders; iron-proxy on the host swaps in real secrets. See SANDBOX.md.
#
# Set by the agent-vm wrapper: MSB_BIN, IRON_PROXY_PATH, GUEST_ENV, TOOLS_DIR
#
# Optional:
#   SANDBOX_EXTRA_RO / SANDBOX_EXTRA_RW - colon-separated additional paths
#   AGENT_VM_MEMORY (4G), AGENT_VM_CPUS (4), AGENT_VM_DOCKER_DISK (20G),
#   AGENT_VM_NIX_DISK (20G)

set -euo pipefail

die() { echo "agent-vm: $*" >&2; exit 1; }

[[ $# -gt 0 ]] || die "no command given"

# shellcheck source=common-helpers.sh
source "$TOOLS_DIR/common-helpers.sh"

# Only the git settings and selected secrets are used from here. Its mount
# lists include the proxy's CA key and host tool caches.
# shellcheck disable=SC2034
SANDBOX_MOUNTS_RO=() SANDBOX_MOUNTS_RW=()
# shellcheck source=setup-sandbox-paths.sh
source "$TOOLS_DIR/setup-sandbox-paths.sh"

os=$(uname -s)
project=$(pwd -P)
[[ "$project" != / && "$project" != "$(cd "$HOME" && pwd -P)" ]] ||
  die "refusing to share $project with the VM; run from a project directory"

# A short path: microsandbox puts Unix sockets under MSB_HOME.
session=$(mktemp -d /tmp/avm-XXXXXX)
iron_pid=""
cleanup() {
  [[ -z "$iron_pid" ]] || kill "$iron_pid" 2>/dev/null || true
  rm -rf "$session"
}
trap cleanup EXIT

# ── Mounts ────────────────────────────────────────────────────────────────────

mounts=()
writable=()
host_binds=()
share() {
  local path=$1 mode=$2
  [[ -e "$path" ]] || return 0
  [[ "$path" != *:* ]] || die "cannot share $path: its name contains ':'"
  local kind="dir"
  [[ -d "$path" ]] || kind="file"
  mounts+=("--mount-$kind" "$path:$path:$mode")
  if [[ "$mode" == ro ]]; then
    host_binds+=(--ro-bind "$path" "$path")
  else
    host_binds+=(--bind "$path" "$path")
    writable+=("$path")
  fi
}

# Shared as a named volume, below.
host_binds+=(--ro-bind /nix/store /nix/store)
share "$project" rw
if git_dir=$(git rev-parse --path-format=absolute --git-dir 2>/dev/null); then
  git_common_dir=$(git rev-parse --path-format=absolute --git-common-dir)
  [[ "$git_common_dir" == "$project"/* ]] || share "$git_common_dir" rw
  [[ "$git_dir" == "$project"/* || "$git_dir" == "$git_common_dir" ||
    "$git_dir" == "$git_common_dir"/* ]] || share "$git_dir" rw
fi
share "$HOME/.agents" ro
share "$HOME/.claude" rw
share "$HOME/.claude.json" rw
share "$HOME/.local/state/work-record" rw
IFS=: read -ra extra <<<"${SANDBOX_EXTRA_RO:-}"
for path in "${extra[@]}"; do share "$path" ro; done
IFS=: read -ra extra <<<"${SANDBOX_EXTRA_RW:-}"
for path in "${extra[@]}"; do share "$path" rw; done

# ── Host guard ────────────────────────────────────────────────────────────────
# The agent is root in the VM and could unmount a read-only mount made there, so
# the host denies these paths to the microsandbox process instead.

protected=()
hidden=()
in_writable() {
  local root
  for root in "${writable[@]}"; do [[ "$1" == "$root"/* ]] && return 0; done
  return 1
}
if [[ -n "${git_common_dir:-}" ]]; then
  mkdir -p "$git_common_dir/hooks"
  protected+=("$git_common_dir/config" "$git_common_dir/hooks")
  # A linked worktree finds its config through these, so an agent could swap in
  # a config that runs commands.
  for path in "$project/.git" "$git_dir/commondir"; do
    [[ ! -f "$path" ]] || protected+=("$path")
  done
fi
# Host shells resolve bare names through these.
IFS=: read -ra path_dirs <<<"$PATH"
for dir in "${path_dirs[@]}"; do
  dir=$(realpath -q "$dir") || continue
  if in_writable "$dir"; then protected+=("$dir"); fi
done
claude_credentials="$HOME/.claude/.credentials.json"
[[ ! -e "$claude_credentials" ]] || hidden+=("$(realpath "$claude_credentials")")

state="$HOME/.local/state/agent-vm"
mkdir -p "$state"
guard=()
if [[ "$os" == Linux ]]; then
  : >"$session/empty"
  # The microsandbox process sees only what it serves to the VM.
  guard=(bwrap --die-with-parent --unshare-pid --proc /proc --dev /dev
    --dev-bind /dev/kvm /dev/kvm --ro-bind /sys /sys --ro-bind /etc /etc
    --ro-bind-try /run/systemd/resolve /run/systemd/resolve
    --ro-bind-try /run/resolvconf /run/resolvconf
    --tmpfs /tmp --setenv TMPDIR /tmp --ro-bind "$session" "$session" --bind "$state" "$state"
    "${host_binds[@]}")
  # A parent that is a mount point cannot be renamed to move the guard aside.
  for path in "${protected[@]}" "${hidden[@]}"; do
    parents=()
    parent=$(dirname "$path")
    while in_writable "$parent"; do
      parents=("$parent" "${parents[@]}")
      parent=$(dirname "$parent")
    done
    for parent in "${parents[@]}"; do guard+=(--bind "$parent" "$parent"); done
  done
  for path in "${protected[@]}"; do guard+=(--ro-bind "$path" "$path"); done
  for path in "${hidden[@]}"; do guard+=(--ro-bind "$session/empty" "$path"); done
  guard+=(--)
else
  profile='(version 1)(allow default)'
  for path in "${protected[@]}" "${hidden[@]}"; do
    [[ "$path" != *[\"\\]* ]] || die "cannot protect $path: unsupported character"
    profile+="(deny file-write* (subpath \"$path\"))"
    parent=$(dirname "$path")
    while in_writable "$parent"; do
      profile+="(deny file-write-unlink (literal \"$parent\"))"
      parent=$(dirname "$parent")
    done
  done
  for path in "${hidden[@]}"; do profile+="(deny file-read-data (literal \"$path\"))"; done
  guard=(/usr/bin/sandbox-exec -p "$profile")
fi

# ── Secrets ───────────────────────────────────────────────────────────────────

guest_env=()
iron_env=()
rules='[]'
add_secret() {
  local name=$1 value=$2 hosts=$3 placeholder
  placeholder="proxy-${name}-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  iron_env+=("$name=$value")
  guest_env+=(-e "$name=$placeholder")
  rules=$(jq -c --arg name "$name" --arg placeholder "$placeholder" --argjson hosts "$hosts" '. + [{
    source: {type: "env", var: $name},
    replace: {proxy_value: $placeholder, match_headers: ["X-Api-Key", "Authorization"]},
    rules: ($hosts | map({host: .}))
  }]' <<<"$rules")
}

while IFS='=' read -r name value; do
  [[ -n "$name" ]] || continue
  case "$name" in
    GH_TOKEN | GITHUB_TOKEN) hosts='["github.com", "*.github.com"]' ;;
    GITEA_TOKEN) hosts=$(jq -nc --arg host "$NIXSMITH_GITEA_HOST" '[$host]') ;;
    ANTHROPIC_API_KEY) hosts='["api.anthropic.com"]' ;;
    *)
      hosts=$(jq -c --arg name "$name" '.[$name] // empty' <<<"$NIXSMITH_SECRET_HOSTS")
      [[ -n "$hosts" ]] || die "$name has no allowed hosts; add them to _secretHosts in $NIXSMITH_SECRETS_FILE"
      ;;
  esac
  add_secret "$name" "$value" "$hosts"
done <<<"$NIXSMITH_SECRETS_ENV"

# The refresh token stays on the host, so a session lasts as long as its access
# token.
if [[ "${1##*/}" == claude && "$NIXSMITH_SECRETS_ENV" != *ANTHROPIC_API_KEY=* ]]; then
  token=$(jq -r --argjson now "$(date +%s)" \
    '.claudeAiOauth | select(.expiresAt / 1000 > $now + 300) | .accessToken // empty' \
    "$claude_credentials" 2>/dev/null) || token=""
  [[ -n "$token" ]] || die "no current Claude login; run 'claude' on the host once to sign in or renew it"
  add_secret CLAUDE_CODE_OAUTH_TOKEN "$token" '["api.anthropic.com"]'
fi
while IFS= read -r pair; do
  [[ -z "$pair" ]] || guest_env+=(-e "$pair")
done <<<"$NIXSMITH_DERIVED_ENV"
unset NIXSMITH_SECRETS_ENV token value

# ── iron-proxy ────────────────────────────────────────────────────────────────

ca_dir="$HOME/.config/nixsmith/iron-proxy"
[[ -f "$ca_dir/ca.crt" ]] || "$IRON_PROXY_PATH" generate-ca --outdir "$ca_dir" >/dev/null
mkdir "$session/guest"
cp "$ca_dir/ca.crt" "$session/guest/ca.crt"

start_proxy() {
  port=$((RANDOM % 20000 + 20000))
  jq -n --arg listen "127.0.0.1:$port" --arg ca "$ca_dir" --argjson secrets "$rules" '{
    dns: {enabled: false},
    proxy: {http_listen: "127.0.0.1:0", https_listen: "127.0.0.1:0", tunnel_listen: $listen},
    metrics: {listen: "127.0.0.1:0"},
    tls: {ca_cert: "\($ca)/ca.crt", ca_key: "\($ca)/ca.key"},
    transforms: [
      {name: "allowlist", config: {warn: true}},
      {name: "secrets", config: {secrets: $secrets}}
    ]
  }' >"$session/iron.yaml"
  env "${iron_env[@]}" "$IRON_PROXY_PATH" -config "$session/iron.yaml" >"$session/iron.log" 2>&1 &
  iron_pid=$!
  for _ in {1..50}; do
    kill -0 "$iron_pid" 2>/dev/null || return 1
    if (: >"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then return 0; fi
    sleep 0.1
  done
  return 1
}
start_proxy || start_proxy || {
  tail -5 "$session/iron.log" >&2
  die "iron-proxy did not start"
}
unset iron_env

# ── Guest ─────────────────────────────────────────────────────────────────────

guest_path="$GUEST_ENV/bin"
# A Linux host's own dev shell runs unchanged in the VM; macOS binaries cannot.
if [[ "$os" == Linux ]]; then
  for dir in "${path_dirs[@]}"; do
    [[ "$dir" != /nix/store/* ]] || guest_path+=":$dir"
  done
fi
guest_path+=":/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

ca=/run/agent-vm/ca.crt
for pair in "HOME=$HOME" "PATH=$guest_path" "TOOLS_DIR=$TOOLS_DIR" \
  "TZDIR=$GUEST_ENV/share/zoneinfo" \
  "SSL_CERT_FILE=$ca" "NIX_SSL_CERT_FILE=$ca" "GIT_SSL_CAINFO=$ca" "CURL_CA_BUNDLE=$ca" \
  "NODE_EXTRA_CA_CERTS=$ca" "REQUESTS_CA_BUNDLE=$ca" \
  GIT_CONFIG_GLOBAL=/dev/null IN_AGENT_SANDBOX=1 IS_SANDBOX=1 AGENT_WORK_DIR=/tmp; do
  guest_env+=(-e "$pair")
done
for name in TERM COLORTERM LANG TZ CLAUDECODE GIT_EDITOR GIT_SEQUENCE_EDITOR DEFAULT_BRANCH \
  AUTHORED_BY_AGENT CLAUDE_CODE_PLUGIN_DIRS CLAUDE_CODE_DISABLE_INLINE_SHELL_RM_PROMPT \
  CLAUDE_CODE_DISABLE_SUBSTITUTION_RM_PROMPT "${!GIT_CONFIG_@}"; do
  [[ "$name" == GIT_CONFIG_GLOBAL || -z "${!name:-}" ]] || guest_env+=(-e "$name=${!name}")
done

zone=$(readlink -f /etc/localtime)
if [[ "$zone" == */zoneinfo/* ]]; then
  ln -s "$GUEST_ENV/share/zoneinfo/${zone##*/zoneinfo/}" "$session/guest/localtime"
fi

# The VM's Nix needs to know which paths the host store already holds. A
# database without a live WAL index opens read-only only as immutable.
for mode in mode=ro immutable=1; do
  rm -f "$session/guest/nix.sqlite"
  ! sqlite3 "file:/nix/var/nix/db/db.sqlite?$mode" \
    "VACUUM INTO '$session/guest/nix.sqlite'" 2>"$session/sqlite.log" || break
done
[[ -s "$session/guest/nix.sqlite" ]] || die "cannot copy the Nix database: $(cat "$session/sqlite.log")"
cp /nix/var/nix/db/schema "$session/guest/nix-schema"

cat >"$session/guest/start" <<'GUEST'
#!/bin/sh
cat /run/agent-vm/ca.crt >>/etc/ssl/certs/ca-certificates.crt
mkdir -p /usr/share && ln -sfn "$TZDIR" /usr/share/zoneinfo
[ ! -L /run/agent-vm/localtime ] || cp -P /run/agent-vm/localtime /etc/localtime

# Builds land in a layer over the host's store, which stays read-only.
mkdir -p /nix/rw/upper /nix/rw/work /nix/rw/var/nix/db /nix/var /etc/nix
# Locks left by host builds are unreadable here and would block Nix, so a
# whiteout hides each one.
for lock in /nix/store/*.lock; do
  [ -e "$lock" ] || mknod "/nix/rw/upper/${lock##*/}" c 0 0
done
mount -t overlay overlay -o lowerdir=/nix/store,upperdir=/nix/rw/upper,workdir=/nix/rw/work /nix/store
mount --bind /nix/rw/var /nix/var
cp /run/agent-vm/nix.sqlite /nix/var/nix/db/db.sqlite
cp /run/agent-vm/nix-schema /nix/var/nix/db/schema
cat >/etc/nix/nix.conf <<'CONF'
experimental-features = nix-command flakes
build-users-group =
CONF

# Test runners build and run programs here, as they can on a normal Linux host.
mount -o remount,exec /dev/shm
bash=$(command -v bash) && ln -sf "$bash" /bin/bash
dockerd >/var/log/dockerd.log 2>&1 &
exec "$@"
GUEST
chmod +x "$session/guest/start"

# Images and volumes persist per project. The disk allows one VM at a time, so
# a second session in the same project gets a temporary one.
project_id=$(printf '%s' "$project" | cksum | cut -d' ' -f1)
disk_size=${AGENT_VM_DOCKER_DISK:-20G}
docker_disk=(--mount-named "docker-$project_id:/var/lib/docker:kind=disk,size=$disk_size")
exec {lock}>"$state/docker-$project_id.lock"
if ! flock -n "$lock"; then
  echo "agent-vm: another session has this project's Docker disk; using a temporary one" >&2
  docker_disk=(--mount-owned "/var/lib/docker:kind=disk,size=$disk_size")
fi

tty=(--no-tty)
[[ ! -t 0 || ! -t 1 ]] || tty=(--tty)

# docker:29-dind, pinned: it supplies dockerd; tools come from the Nix store.
image=docker@sha256:2e5afaf0dca61bfd7da2939d4d446772b9fdcd2f9da0d18a4613d4a454dfb30c
name="agent-$project_id-$$"

export MSB_HOME="$state/msb"
# microsandbox sizes a --mount-dir directory before the first overlay mount on
# it, which takes minutes for a Nix store. Named volumes are not sized.
store="$MSB_HOME/volumes/nix-store"
if [[ ! -L "$store" ]]; then
  # Another launch may be doing the same, or an earlier one was interrupted.
  "$MSB_BIN" volume create --quiet nix-store >/dev/null 2>&1 || true
  rmdir "$store" 2>/dev/null || true
  ln -sfnT /nix/store "$store"
fi

status=0
"${guard[@]}" "$MSB_BIN" run --quiet --name "$name" "${tty[@]}" \
  --memory "${AGENT_VM_MEMORY:-4G}" --cpus "${AGENT_VM_CPUS:-4}" \
  --root-disk 20G --proxy "http://127.0.0.1:$port" \
  --mount-named nix-store:/nix/store:ro,follow-root-symlinks \
  "${mounts[@]}" --mount-dir "$session/guest:/run/agent-vm:ro" "${docker_disk[@]}" \
  --mount-owned "/nix/rw:kind=disk,size=${AGENT_VM_NIX_DISK:-20G}" \
  "${guest_env[@]}" --workdir "$project" --entrypoint /run/agent-vm/start \
  "$image" -- "$@" || status=$?
"$MSB_BIN" rm --quiet -f "$name" >/dev/null || true
exit "$status"
