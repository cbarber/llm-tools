# Agent API Authentication

Supplements `setup-agent-api-tokens.sh` script.

## Architecture

Agents use separate authentication mechanisms:

- **Fine-grained PAT**: Git operations (push/pull/fetch) for GitHub, and PR/issue operations
- **Deploy keys (SSH)**: Git operations for non-GitHub hosts (GitLab, Gitea)
- **LLM credentials**: Scoped API keys and OpenCode OAuth grants
- **Namespace**: `~/.config/nixsmith/`

Git credentials are configured automatically on first shell entry. Inside the
sandbox, the PAT is injected as a git credential helper so all GitHub remotes
use HTTPS regardless of how the repo was cloned or what URL rewrites exist in
the host gitconfig.

## GitHub Token

GitHub fine-grained PATs are stored in `secrets.json` under the `repos` key,
keyed by a normalized repository URL prefix such as `github.com/cbarber`.

**Token name on GitHub:** `nixsmith - <hostname> - <owner>`

**Requirements:**

- Expiration: No expiration
- Repository access: Repositories owned by `<owner>`
- Permissions:
  - Contents: Read and write
  - Pull requests: Read and write
  - Metadata: Read (auto-included)

**Caveat:** Pushing changes to `.github/workflows/` requires the `Workflows`
permission. Add it only if the agent needs to modify CI configuration.

**Setup:** run `tools/setup-agent-api-tokens.sh` — it opens the GitHub token
creation page, verifies the token, and writes it into `secrets.json`.

The token is injected into the sandbox as `GH_TOKEN` via `--setenv` and used
by `git-credential-nixsmith` for HTTPS git operations. It is never written into
the session gitconfig or any temp file.

## Gitea Token

**Requirements:**

- Token name: `nixsmith - {hostname}`
- Scopes: `write:repository`, `write:issue`
- Note: Token grants access to all user repositories (Gitea limitation)

The authoritative token is stored as `GITEA_TOKEN` in `secrets.json`, keyed by
a normalized repository URL prefix such as `git.thingiedoo.com/cbarber`.
Inside the sandbox, `GITEA_INSTANCE_URL` is derived from the matched origin and
Tea uses both variables to construct an in-memory login. No Tea configuration
file is generated. Credential-proxy substitution for `GITEA_TOKEN` is restricted
to that origin host.

**Gitea:**

1. Visit: {gitea-url}/user/settings/applications
2. Generate token with required scopes
3. Run `tools/setup-agent-api-tokens.sh` and paste the token; the script verifies
   it using Tea's environment login and writes it to `secrets.json`.

After successful verification, setup removes the legacy
`~/.config/nixsmith/tea/config.yml` credential file created by older versions.

## forge CLI Usage

**Tool:** `forge` - Unified CLI wrapper that auto-detects GitHub vs Gitea from git remote.

### Health check

Before debugging auth failures, run:

```bash
forge doctor
```

Reports: git state, token file presence, live `gh auth status`, required tools in PATH,
sandbox mount lists (`NIXSMITH_SANDBOX_RO`/`NIXSMITH_SANDBOX_RW`), and filesystem
probes — all with `OK`/`WARN`/`FAIL` prefixes.

### Creating a PR from Agent Work

**Complete workflow:**

```bash
# After completing work
git push -u origin agent/llm-tools-xyz

# Create PR
forge pr create \
  --title "Fix validation logic" \
  --body "Addresses feedback from previous review.: Fix validation logic" \
  --body "Tests failing on line 42. Need guidance on edge case handling."
```

### PR Guidelines

**Draft PRs:**

- Use `--draft` when tests fail or work is incomplete
- Draft PRs document blockers and partial progress
- CI may not run on drafts (saves action minutes)

**PR Body:**

- Focus on WHY (motivation, rationale, context)
- If draft: clearly state what's blocking completion
- Avoid itemizing implementation details

**Commit Hygiene:**

- Use `git commit --fixup=<sha>` when addressing review feedback
- Agent maintains atomic commits per the original work
- User handles final `git rebase --autosquash` if needed

**Approval:**

- Agents cannot approve their own PRs
- CI must pass before merge
- User provides final approval via: `forge pr approve <number>`

### forge CLI Reference

**Diagnostics:**

```bash
forge doctor                  # Sandbox health check
```

**PR Operations:**

```bash
forge pr create --title "..." --body "..." [--draft]
forge pr view <number> [--comments] [--json]
forge pr comment <number> "text"
forge pr list [--state=open|closed] [--json]
forge pr checkout <number>
forge pr approve <number>
```

**Issue Operations:**

```bash
forge issue list [--state=open|closed] [--json]
forge issue show <number> [--json]
```

**Notes:**

- Auto-detects GitHub vs Gitea from git remote
- Normalizes flag differences (`--body` vs `--description`)
- JSON output format is forge-specific (not normalized)
- Requires `gh` (GitHub) or `tea` (Gitea) CLI to be available

## Troubleshooting

**forge authentication fails:**

```bash
forge doctor          # Start here — shows token file path and live auth status
```

- Test Gitea inside the agent sandbox: `tea repos list`

**Token verification fails:**

- Ensure correct permissions were granted
- Recreate token with correct scopes
- For GitHub: Use fine-grained PAT, not classic PAT

**Permission errors:**

- Check directory mode: `chmod 700 ~/.config/nixsmith`

## LLM API Keys

LLM provider credentials are injected into the sandbox via
`~/.config/nixsmith/secrets.json`. They are never sourced into the outer shell.

**File:** `~/.config/nixsmith/secrets.json` (mode `600`)

**Format:**

```json
{
  "repos": {
    "github.com/acmecorp": {
      "ANTHROPIC_API_KEY": "sk-ant-work-...",
      "GH_TOKEN": "ghp_...",
      "_opencodeAuth": {
        "oauthProviders": ["openai"]
      },
      "_claudeAuth": {
        "oauth": true
      }
    }
  },
  "paths": {
    "/home/alice/src/work-project": {
      "ANTHROPIC_API_KEY": "sk-ant-work-..."
    },
    "/home/alice/src": {
      "ANTHROPIC_API_KEY": "sk-ant-personal-..."
    }
  }
}
```

**Matching:** origin URLs are normalized to lowercase `host/path` values with
the scheme, SSH user, trailing slash, and `.git` suffix removed. The longest
boundary-delimited `repos` prefix wins over `paths`, so an owner scope such as
`github.com/cbarber` can be overridden by `github.com/cbarber/llm-tools`.
Under `paths`, the longest boundary-delimited prefix of `pwd` wins.

**Injection:** at sandbox launch, matched API keys are replaced with per-session
tokens. `iron-proxy` substitutes the real values in outbound requests, so the
agent does not receive the raw API keys. The current wrapper falls back to direct
environment injection if `iron-proxy` is unavailable or fails to start.

**Secret hosts:** `_secretHosts` names the hosts that may receive each variable,
for example `"_secretHosts": {"JIRA_TOKEN": ["acme.atlassian.net"]}`. Only the
agent VM (`SANDBOX.md`) uses it, and it requires an entry for every variable
other than the GitHub, Gitea and Anthropic ones.

**Supported variables** (non-exhaustive):

| Provider | Variable |
| --- | --- |
| Anthropic | `ANTHROPIC_API_KEY` |
| OpenAI | `OPENAI_API_KEY` |
| Google Vertex | `GOOGLE_APPLICATION_CREDENTIALS`, `GOOGLE_CLOUD_PROJECT` |
| AWS Bedrock | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_BEARER_TOKEN_BEDROCK` |
| Azure OpenAI | `AZURE_OPENAI_API_KEY`, `AZURE_RESOURCE_NAME` |
| GitHub | `GH_TOKEN` |
| Gitea | `GITEA_TOKEN` |
| GitLab | `GITLAB_TOKEN` |
| Groq | `GROQ_API_KEY` |
| Mistral | `MISTRAL_API_KEY` |
| xAI | `XAI_API_KEY` |
| OpenRouter | `OPENROUTER_API_KEY` |
| NVIDIA | `NVIDIA_API_KEY` |
| DigitalOcean | `DIGITALOCEAN_ACCESS_TOKEN` |

Any valid environment-variable name except the reserved `_opencodeAuth` and
`_claudeAuth` objects is treated as a credential. The list above is guidance,
not a restriction.

**Setup:**

```bash
mkdir -p ~/.config/nixsmith
# create/edit the file
chmod 600 ~/.config/nixsmith/secrets.json
```

Run `forge doctor` to verify the file is found, permissions are correct, and a
pattern matches the current project.

### Agent credential file isolation

OpenCode stores credentials in `~/.local/share/opencode/auth.json`. For a
sandboxed OpenCode launch, `_opencodeAuth.oauthProviders` grants access to only
the named OAuth entries from that canonical file. The filtered map is validated
and exported through `OPENCODE_AUTH_CONTENT`; missing, malformed, or expired
entries abort launch.

The canonical `auth.json` is unreadable and unwritable inside Fence. Other
OpenCode state under `~/.local/share/opencode` remains available. OAuth values
are necessarily visible to OpenCode and subprocesses through the environment;
unlike API keys, they are not obfuscated by `iron-proxy`.

Authenticate outside Fence with upstream OpenCode:

```bash
nix develop github:cbarber/llm-tools#opencode-auth --command opencode auth login \
  --provider openai --method "ChatGPT Pro/Plus (browser)"
```

The auth shell clears inherited `OPENCODE_AUTH_CONTENT` and updates the
canonical file without exposing it to the agent. If OAuth expires during an
active session, OpenCode cannot persist an upstream refresh because canonical
writes are denied. Re-run the authentication command and restart the agent;
the next launch also prints the command when it detects the expired credential.

Claude Code stores credentials in `~/.claude/.credentials.json`. Setting
`_claudeAuth.oauth` to `true` hands the `claudeAiOauth` entry to a sandboxed
Claude Code launch and makes the canonical file unreadable and unwritable inside
Fence. The entry is validated and exported as `CLAUDE_CODE_OAUTH_TOKEN`,
`CLAUDE_CODE_OAUTH_REFRESH_TOKEN`, and `CLAUDE_CODE_OAUTH_SCOPES`; missing,
malformed, or expired credentials abort launch. Other Claude Code state under
`~/.claude` remains available. As with OpenCode, OAuth values are visible to the
agent through the environment and are not obfuscated by `iron-proxy`.

Because Claude Code performs the OAuth exchange from the environment, the
sandbox renews its own access token without the canonical file. Launch is
therefore gated on `refreshTokenExpiresAt` rather than `expiresAt`: the access
token lives about twelve hours and is expected to be stale, while the refresh
token lasts about thirty days and is what actually requires a new browser login.

The grant is opt-in. Without it nothing is exported and the canonical file stays
readable, so Claude Code's own browser login keeps working inside the sandbox.

Authenticate outside Fence with upstream Claude Code:

```bash
nix develop github:cbarber/llm-tools#claude-code-auth --command claude auth login
```

The auth shell clears inherited `CLAUDE_CODE_OAUTH_*` values and updates the
canonical file without exposing it to the agent.

### Outer shell isolation

After sourcing `.env` files, `setup-shared-shell.sh` unsets all known AI-provider
and forge credentials from the outer shell. This prevents credentials set in
`.env` or the environment from leaking into the sandbox via shell inheritance.
Credentials reach the sandbox exclusively through secrets.json `--setenv`
injection.

The blocklist covers: `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`,
`CLAUDE_CODE_OAUTH_TOKEN`, `CLAUDE_CODE_OAUTH_REFRESH_TOKEN`,
`CLAUDE_CODE_OAUTH_SCOPES`, `CLAUDE_CODE_USE_BEDROCK/VERTEX/FOUNDRY`,
`OPENAI_API_KEY`, `GOOGLE_APPLICATION_CREDENTIALS`, `GOOGLE_CLOUD_PROJECT`,
`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`,
`AWS_BEARER_TOKEN_BEDROCK`, `AZURE_OPENAI_API_KEY`, `AZURE_RESOURCE_NAME`,
`GH_TOKEN`, `GITHUB_TOKEN`, `GITEA_TOKEN`, `GITEA_INSTANCE_URL`, `GITLAB_TOKEN`,
`CLOUDFLARE_API_TOKEN`, `NVIDIA_API_KEY`,
`DIGITALOCEAN_ACCESS_TOKEN`, `GROQ_API_KEY`, `MISTRAL_API_KEY`, `XAI_API_KEY`,
`OPENROUTER_API_KEY`.

## Reviewing LLM Commits

During `git rebase -i`, stamp each reviewed commit with a `Reviewed-By` trailer
to mark it as human-verified. `pr-poll` removes the draft state and
`needs-human-review` label automatically once all `Authored-By` commits are stamped.

Add this to your Neovim config to insert the trailer from the current git identity:

```lua
vim.keymap.set('n', '<leader>rv', function()
  local name = vim.fn.system('git config user.name'):gsub('\n', '')
  local email = vim.fn.system('git config user.email'):gsub('\n', '')
  local trailer = 'Reviewed-By: ' .. name .. ' <' .. email .. '>'
  vim.api.nvim_put({ trailer }, 'l', true, true)
end, { desc = 'Insert Reviewed-By trailer' })
```

Use it while editing a commit message buffer during `git rebase -i --edit`.
