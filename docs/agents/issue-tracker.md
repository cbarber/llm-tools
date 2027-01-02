# Issue tracker: Backlog.md

Issues for this repo live as Backlog.md tasks in `backlog/`, one Markdown
file per task. Use the `backlog` CLI from the repository root for every
operation; never edit task files by hand. Task IDs look like `TASK-42`.

## Conventions

- **Create an issue**: `backlog task create "<title>" -d "<description>" --ac "<criterion>" --ref <path>`, one `--ac` per acceptance criterion and one `--ref` per spec or design it points to.
- **Read an issue**: `backlog task <id> --plain`.
- **List issues**: `backlog task list --plain`, filtered with `--status "<status>"` or `-l <label>`. Statuses are `To Do`, `In Progress`, and `Done`.
- **Make a sub-issue**: `--parent <id>` on `backlog task create`.
- **Blocking**: `--dep <id>` on `backlog task create`, or `backlog task edit <id> --dep <id>`, one per blocking task. A task is unblocked when every task it depends on is `Done`; `backlog task view <id> --json` reports that as `isReady`.
- **Comment on an issue**: `backlog task edit <id> --comment "<text>"`.
- **Apply / remove labels**: `backlog task edit <id> --add-label <label>` / `--remove-label <label>`.
- **Close**: `backlog task edit <id> --status Done --check-ac <n>`, one `--check-ac` per satisfied criterion.

Every operation that changes a task changes its file under `backlog/`;
commit that file like any other change. `autoCommit` stays off
(`backlog config get autoCommit` prints `false`): with it on, Backlog.md
commits each task change by itself, so no task could close in the commit
that completes its work.

## When a skill says "publish to the issue tracker"

Create a task with `backlog task create`, then commit the new task files
together in one `chore(backlog)` commit.

## When a skill says "fetch the relevant ticket"

Run `backlog task <id> --plain`.

## Implementation operations

The coordinated workflow (`/mojo-implement`, `/mojo-review`) runs these.
Fill in the angle-bracketed values.

### List a ticket set's status and blockers

Prints each ticket of the set in the given order with its status and,
for an open ticket, whether it is blocked, then the first open unblocked
ticket in that order. It selects nothing while `autoCommit` is on.
`backlog task complete <id>` moves a `Done` task to `backlog/completed/`,
which `backlog task list` leaves out; `backlog task view` still finds it.

```bash
ids=(<ticket IDs, in order>)
if [[ $(backlog config get autoCommit 2>/dev/null) == true ]]; then
  echo "backlog autoCommit is on, so no ticket can close in the commit that completes its work; ask the human to turn it off (backlog config set autoCommit false)."
else
  tasks=$(backlog task list --json)
  for id in $(jq -r --argjson l "$tasks" '$ARGS.positional | map(ascii_upcase) - [$l.tasks[].id | ascii_upcase] | .[]' --null-input --args "${ids[@]}"); do
    if task=$(backlog task view "$id" --json 2>/dev/null); then
      tasks=$(jq --argjson t "$task" '.tasks += [$t.task | select(.status == "Done")]' <<<"$tasks")
    fi
  done
  jq -r '
    (.tasks | map({key: (.id | ascii_upcase), value: .}) | from_entries) as $by
    | [$ARGS.positional[] | ascii_upcase | {id: ., t: $by[.]}] as $s
    | ($s | map(select(.t != null and .t.status != "Done"))) as $open
    | ($open | map(select(.t.isReady))) as $ready
    | ($s[] | if .t == null then "  \(.id)  not found"
        else "  \(.id)  \(.t.status)\(if .t.status == "Done" then "" elif .t.isReady then ", unblocked" else ", blocked" end)  \(.t.title)" end),
      (if ($ready | length) > 0 then "Next unblocked ticket: \($ready[0].id) - \($ready[0].t.title)"
       elif ($open | length) == 0 and ($s | all(.t != null)) then "Next unblocked ticket: none; all \($s | length) tickets are Done."
       else "Next unblocked ticket: none; remaining tickets are blocked or missing: \($s | map(select(.t == null or .t.status != "Done") | .id) | join(", "))"
       end)
  ' --args "${ids[@]}" <<<"$tasks"
fi
```

### Close a ticket in its completing commit

Run `backlog task edit <id> --status Done --check-ac <n>` for each
satisfied criterion and stage the task file in the commit that completes
the work. Leave an unmet criterion unchecked and the task open.

### Verify the close sits in the completing commit

Prints the one commit since the base that set the ticket `Done`, and
fails unless exactly one did and that commit also changes files outside
`backlog/`. A ticket closed in a separate bookkeeping commit fails.

```bash
file=$(backlog task view <id> --json | jq -r .task.path)
closing=$(git log --format=%H -G '^status: Done' <base>..HEAD -- "$file")
[[ $(wc -w <<<"$closing") == 1 && -n $(git diff-tree --no-commit-id --name-only -r "$closing" -- . ':!backlog') ]] &&
  echo "$closing"
```

### Create follow-up tickets

Create each follow-up with
`backlog task create "<title>" -l follow-up --ref <id> -d "Follow-up from <id> review. ..."`,
then commit all of them together in one `chore(backlog)` commit.

### List in-progress work

Run `backlog task list --status "In Progress" --plain`.
