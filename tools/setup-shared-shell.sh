#!/usr/bin/env bash
set -euo pipefail
# Shared shell setup sourced by all agent environments.
# Callers must set TOOLS_DIR and AGENT_ENV_CONFIG_DIR before sourcing this file.

export DEFAULT_BRANCH
DEFAULT_BRANCH=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/origin/||' || echo "main")

# shellcheck source=common-helpers.sh
source "${TOOLS_DIR}/common-helpers.sh"

# Installs this repo's entries (skill directories, agent files) into the
# shared directory $2. $1 lists retired entries, one name per line; the rest
# are the entries.
install_repo_entries() {
  local retired_list=$1 target=$2
  shift 2
  # Other sources install into the same directory, so only entries named in
  # this repo's manifest are ever updated in place or removed.
  local manifest="$target/.llm-tools-installed"
  # Another source's entry of the same name waits here while this repo's
  # copy replaces it, and returns when that copy is removed.
  local displaced
  displaced="$(dirname "$target")/.llm-tools-displaced"
  # Checkouts of other branches share the manifest and may still have an
  # entry this one lacks, so only entries the repo lists as retired are removed.
  local retired=() previous=() installed=() kept=() entry name dest
  mapfile -t retired < <(grep -Ex '[A-Za-z0-9_-][A-Za-z0-9._-]*' "$retired_list" 2>/dev/null)
  if [[ -f "$manifest" ]]; then
    mapfile -t previous <"$manifest"
  else
    # Installs before the manifest wrote into any same-named directory; only
    # mojo- names are certainly this repo's.
    for name in "${retired[@]}" "$@"; do
      name=$(basename "$name")
      [[ "$name" == mojo-* ]] && previous+=("$name")
    done
  fi
  for entry in "$@"; do
    [[ -e "$entry" ]] || continue
    name=$(basename "$entry")
    dest="$target/${name}"
    if [[ -L "$dest" || (-e "$dest" && " ${previous[*]} " != *" ${name} "*) ]]; then
      [[ -e "$displaced/$name" || -L "$displaced/$name" ]] && continue
      mkdir -p "$displaced" 2>/dev/null && mv "$dest" "$displaced/$name" 2>/dev/null || continue
    fi
    if [[ -d "$entry" ]]; then
      mkdir -p "$dest" 2>/dev/null || true
      rsync --checksum --recursive "${entry}" "$dest/" 2>/dev/null || true
    else
      mkdir -p "$target" 2>/dev/null || true
      rsync --checksum "${entry}" "$dest" 2>/dev/null || true
    fi
    installed+=("$name")
  done
  for name in "${previous[@]}"; do
    [[ "$name" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] || continue
    [[ " ${installed[*]} " == *" ${name} "* ]] && continue
    if [[ " ${retired[*]} " != *" ${name} "* ]]; then
      kept+=("$name")
      continue
    fi
    dest="$target/${name}"
    # The install only creates real files and directories; a symlink is
    # someone else's.
    [[ -L "$dest" ]] && continue
    # Some installed skill directories are read-only.
    chmod -R u+w "$dest" 2>/dev/null || true
    rm -rf "$dest" 2>/dev/null || true
    if [[ ! -e "$dest" && (-e "$displaced/$name" || -L "$displaced/$name") ]]; then
      mv "$displaced/$name" "$dest" 2>/dev/null || true
    fi
  done
  printf '%s\n' "${installed[@]}" "${kept[@]}" >"$manifest" 2>/dev/null || true
}

if [[ -n "${AGENTS_SKILLS_DIR:-}" && -d "${AGENTS_SKILLS_DIR}" ]]; then
  install_repo_entries "${AGENTS_SKILLS_DIR}/retired" "$HOME/.agents/skills" "${AGENTS_SKILLS_DIR}"/*/
fi
# Only the Claude Code shell sets this: its role agents are Claude Code's.
if [[ -n "${CLAUDE_AGENTS_DIR:-}" && -d "${CLAUDE_AGENTS_DIR}" ]]; then
  install_repo_entries "${CLAUDE_AGENTS_DIR}/retired" "$HOME/.claude/agents" "${CLAUDE_AGENTS_DIR}"/*.md
fi
unset -f install_repo_entries

[[ -f .env ]] && source .env
[[ -f "${AGENT_ENV_CONFIG_DIR}/.env" ]] && source "${AGENT_ENV_CONFIG_DIR}/.env"

# Strip known credentials from the outer shell after .env sourcing.
# These vars are injected exclusively into the sandbox via secrets.json --setenv,
# preventing them from leaking across projects through shell inheritance.
for _blocklist_var in \
  ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN \
  CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CODE_OAUTH_REFRESH_TOKEN CLAUDE_CODE_OAUTH_SCOPES \
  CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \
  OPENAI_API_KEY \
  GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_BEARER_TOKEN_BEDROCK \
  AZURE_OPENAI_API_KEY AZURE_RESOURCE_NAME \
  GH_TOKEN GITHUB_TOKEN GITEA_TOKEN GITEA_INSTANCE_URL GITLAB_TOKEN \
  CLOUDFLARE_API_TOKEN \
  NVIDIA_API_KEY \
  DIGITALOCEAN_ACCESS_TOKEN \
  GROQ_API_KEY MISTRAL_API_KEY XAI_API_KEY OPENROUTER_API_KEY; do
  unset "${_blocklist_var}"
done
unset _blocklist_var

if [[ "${SKIP_AGENT_SETUP:-}" != "true" ]] && git remote -v &>/dev/null 2>&1; then
  "${TOOLS_DIR}/setup-agent-api-tokens.sh" || {
    echo "Error: API token setup failed" >&2
    exit 1
  }

fi
