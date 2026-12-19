# Where this week's Claude Code tokens went

**Scope.** All Claude Code transcripts from the 7 days to 2026-12-16: kaldrift, llm-tools, llm-tools-evals, mcguirks, logflow and the tinydb eval workdir.

**Weighting.** Tokens are weighted by API price: input + 1.25×cache write + 0.1×cache read + 5×output. That gives about 267M for the week. The subscription doesn't count tokens this way exactly, so treat shares as approximate.

**Re-measuring.** The analysis scripts in [token-spend-2026-12-16/](token-spend-2026-12-16/) are the baseline. Re-run them after each change; they read `~/.claude/projects`. `agg2.py` and `carry2.py` supersede `agg.py` and `carry.py`; `carry2.py` and `subagents.py` import `cmdkey.py`.

## Data

- **D1. By agent:** subagents 60% (163M), orchestrators 39%. 12 mojo-implement orchestrators cost 104.5M over 3,900 calls, re-sending about 176k tokens of context per call.
- **D2. Subagents by role:**

  | role | share of subagent spend | median run | largest run |
  | --- | --- | --- | --- |
  | implement | 53% | 0.39M | 19.7M |
  | review | 25% | 0.09M | 2.7M |
  | re-review | 9% | 0.14M | 1.5M |

- **D3. Implementer long tail:** kaldrift tickets 07 and 30 cost 31M together, 36% of implementer spend and 12% of the week. They ran 243–285 turns against a median of 36, with context peaking at 350–478k. Neither was reviewed more than once.
- **D4. Starting context:** every subagent starts with about 29k tokens, re-sent on every turn: 29M, or 18% of subagent spend.
  - The skill listing is the biggest part visible in transcripts, at about 5k tokens.
  - Over half of the listing is the claude.ai-synced `anthropic-skills`.
  - About 20k is system prompt and tool schemas, which transcripts don't record.
- **D5. Probe 1, blocking the Skill tool:** `disallowedTools: Skill` removed the skill listing entirely and cut the first-call context by 7,897 tokens.
- **D6. Probe 2, preloading with Skill blocked:** preloaded skills (`skills: [mojo-review]`) still loaded. When mojo-review said to load mojo-commit, the locked agent read its `SKILL.md` instead, so the embedded shell block didn't run. Outside bypass mode, the preloaded skill's shell block failed the permission check (`${VAR:-}`) and stopped the agent before it did anything.
- **D7. Reviews after the review fix:**

  | | before | after |
  | --- | --- | --- |
  | review runs per ticket | 1–10 | 1 |
  | review cost per ticket | 0.4–5.6M | 0.4–2.3M |
  | cost per review run | ~0.3M | ~1.7M |

  The cutoff is the commit time of `93240fd`, and only 5 tickets come after it.
- **D8. Idle orchestrators:** 54 full cache rebuilds after more than an hour idle cost 10.8M (about 4%).
- **D9. Shell file reads:**
  - Reading files through the shell (`cat`, `sed -n`) is about 22% of the measured tool-output cost, against about 6% for the `Read` tool.
  - The nix and cargo noise you suspected is real but negligible.

## H1. Cost is context size × turns

The levers are what every agent starts with and how long one context runs, not individual tool calls. H2 tests the first lever and H3 the second.

- **Evidence:** D1, D4, D3.
- **Change:** none of its own.
- **Confirmed if:** H2's and H3's changes cut weighted cost per ticket roughly in proportion to smaller starting context × turns.
- **Refuted if:** starting context drops (D4) but per-ticket cost barely moves, meaning the cost lives in output or the ~20k system prompt.

## H2. Role agents with preloaded skills and `Skill` blocked save 5–8k tokens per turn without losing quality

- **Evidence:** D4, D5, D6.
- **Changes:**
  1. Turn off `anthropic-skills` for agent work.
  2. Trim the skill descriptions, which go to every agent, rather than the skill bodies.
  3. Define implementer and reviewer agents with `skills:` preloaded, `disallowedTools: Skill`, and a fixed model and effort. Spawn them by type from mojo-implement.
  4. Add a tool that runs a skill's embedded shell blocks, so a skill read from its file still gets its preamble (D6). Make sure eval runs use bypass mode or that tool.
- **Confirmed if:** locked agents start about 5–8k smaller, as in D5, while eval pass rate and review findings per ticket hold on the same tasks.
- **Refuted if:** eval pass rate drops, reviewers miss defects the open agents caught, or agents waste turns working around a missing skill.

## H3. The implementer long tail is single runs that keep going, not rework

- **Evidence:** D3, D2.
- **Change:** cap implementer turns or context, and have the implementer stop and report at the cap. What the implementer should do at the cap is still open.
- **Confirmed if:** the long runs are mostly fresh work (edits, tests, screenshots), and a cap at about 3–4× the median turn count stops only those runs while the tickets still finish within a re-dispatch.
- **Refuted if:** the long runs contain post-review corrections, which points at the review process (H4) instead, or capped tickets need as many tokens across re-dispatches.

## H4. One review per ticket lowers total review cost per ticket, even though each review run is larger

- **Evidence:** D7, D2.
- **Change:** already made (`93240fd`). What's left is verifying it.
- **Confirmed if:** over more post-fix tickets, review cost per ticket and review cost ÷ implementer cost stay below the pre-fix range.
- **Refuted if:** large single reviews (~1.7M) push per-ticket review cost back to pre-fix levels, or defects found after merge rise.

## H5. Idle-orchestrator rebuilds shrink if the context is reduced before a break

- **Evidence:** D8, D1.
- **Change:** before a long break, compact the orchestrator, or hand off and resume.
- **Confirmed if:** a resumed session's first call writes noticeably less than the ~160k average rebuild, with no extra turns to recover state.
- **Refuted if:** handoff and resume plus the recovery turns cost as much as carrying the history forward.

## H6. Reading files through the shell is just how the agent reads, not waste (unproven)

- **Evidence:** D9.
- **Change:** none until measured.
- **Confirmed if:** whole-file reads that the agent never used, and re-reads within one context, turn out rare.
- **Refuted if:** a large share of shell reads are whole files where a grep or a range would have served, or the same file is re-read within one context.
