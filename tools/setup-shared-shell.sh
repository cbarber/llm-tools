#!/usr/bin/env bash
set -euo pipefail
# Shared shell setup sourced by all agent environments.
# Callers must set TOOLS_DIR and AGENT_ENV_CONFIG_DIR before sourcing this file.

export DEFAULT_BRANCH
DEFAULT_BRANCH=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/origin/||' || echo "main")

# shellcheck source=common-helpers.sh
source "${TOOLS_DIR}/common-helpers.sh"

if [[ -n "${AGENTS_SKILLS_DIR:-}" && -d "${AGENTS_SKILLS_DIR}" ]]; then
  # Other sources install into the same directory, so only skills named in
  # this repo's manifest are ever updated in place or removed.
  skills_manifest="$HOME/.agents/skills/.llm-tools-installed"
  # Another source's skill of the same name waits here while this repo's
  # copy replaces it, and returns when that copy is removed.
  displaced_skills="$HOME/.agents/.llm-tools-displaced"
  # Checkouts of other branches share the manifest and may still have a skill
  # this one lacks, so only skills the repo lists as retired are removed.
  retired_skills=()
  mapfile -t retired_skills < <(grep -Ex '[A-Za-z0-9_-][A-Za-z0-9._-]*' "${AGENTS_SKILLS_DIR}/retired" 2>/dev/null)
  previous_skills=()
  if [[ -f "$skills_manifest" ]]; then
    mapfile -t previous_skills <"$skills_manifest"
  else
    # Installs before the manifest wrote into any same-named directory; only
    # mojo- names are certainly this repo's.
    for skill_name in "${retired_skills[@]}" "${AGENTS_SKILLS_DIR}"/*/; do
      skill_name=$(basename "$skill_name")
      [[ "$skill_name" == mojo-* ]] && previous_skills+=("$skill_name")
    done
  fi
  installed_skills=()
  for skill_dir in "${AGENTS_SKILLS_DIR}"/*/; do
    skill_name=$(basename "$skill_dir")
    dest="$HOME/.agents/skills/${skill_name}"
    if [[ -L "$dest" || (-e "$dest" && " ${previous_skills[*]} " != *" ${skill_name} "*) ]]; then
      [[ -e "$displaced_skills/$skill_name" || -L "$displaced_skills/$skill_name" ]] && continue
      mkdir -p "$displaced_skills" 2>/dev/null && mv "$dest" "$displaced_skills/$skill_name" 2>/dev/null || continue
    fi
    mkdir -p "$dest" 2>/dev/null || true
    rsync --checksum --recursive "${skill_dir}" "$dest/" 2>/dev/null || true
    installed_skills+=("$skill_name")
  done
  kept_skills=()
  for skill_name in "${previous_skills[@]}"; do
    [[ "$skill_name" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] || continue
    [[ " ${installed_skills[*]} " == *" ${skill_name} "* ]] && continue
    if [[ " ${retired_skills[*]} " != *" ${skill_name} "* ]]; then
      kept_skills+=("$skill_name")
      continue
    fi
    dest="$HOME/.agents/skills/${skill_name}"
    # The install only creates real directories; a symlink is someone else's.
    [[ -L "$dest" ]] && continue
    # Some installed skill directories are read-only.
    chmod -R u+w "$dest" 2>/dev/null || true
    rm -rf "$dest" 2>/dev/null || true
    if [[ ! -e "$dest" && (-e "$displaced_skills/$skill_name" || -L "$displaced_skills/$skill_name") ]]; then
      mv "$displaced_skills/$skill_name" "$dest" 2>/dev/null || true
    fi
  done
  printf '%s\n' "${installed_skills[@]}" "${kept_skills[@]}" >"$skills_manifest" 2>/dev/null || true
  unset skills_manifest displaced_skills retired_skills previous_skills installed_skills kept_skills
fi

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
