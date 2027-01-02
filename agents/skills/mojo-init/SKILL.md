---
name: mojo-init
description: Initialize session with repo state and available work
once: true
triggers:
  - event: chat.message
---

# mojo-init

You are running in a sandboxed environment by default. The sandbox isolates filesystem access while allowing read-write to the current project directory and necessary git directories. Check `IN_AGENT_SANDBOX` environment variable to confirm sandbox status.

**Repository state and active work:**

```!
if [[ -n "${OPENCODE:-}" ]]; then
  echo "Agent: OpenCode"
elif [[ -n "${CLAUDECODE:-}" ]]; then
  echo "Agent: Claude Code"
else
  echo "Agent: Unknown"
fi

if [[ -n "${IN_AGENT_SANDBOX:-}" ]]; then
  echo "Sandbox: enabled"
else
  echo "Sandbox: disabled"
fi

echo ""

echo "Git status:"
git status --short --branch

# Only the coordinator writes the record; this shows it and skips checkouts
# without one.
if command -v work-record >/dev/null && record=$(work-record read 2>&1); then
  echo ""
  echo "Work record ($(work-record path)):"
  jq -r '"  current_ticket: \(.current_ticket)", "  next_action: \(.next_action)",
    "  human_gate: \(.human_gate)", "  correction_round: \(.correction_round)",
    "  complete: \(.complete)"' <<<"$record" || true
elif [[ "${record:-}" == *inconsistent* ]]; then
  echo ""
  echo "$record"
fi
```

For active work, run the issue tracker doc's "List in-progress work"
operation; skip it when no issue tracker was provided to you.

Before your first edit, load the mojo-edit-nudge skill and follow its edit rules.
