# Fixed setup of new tower sessions

Measured on 2026-11-29 with Claude Code 2.1.319 and Codex CLI 0.172.0. The
[probe](session-setup-probes/README.md) replaced each task prompt with `Reply with OK.`
and made no tool call. The Claude implementor and Codex implementor ran in the T101
worktree. The Claude orchestrator ran in the main checkout. The implementor launch
arguments came from `lib/tower-dispatch.sh:9-13,182-214`; the orchestrator used
`bin/tower-orchestrate` and the card's corrected `--model claude-opus-5-5`.

Run the complete measurement with:

```sh
bash docs/token-cost/session-setup-probes/run.sh --prior-spend-usd 0.2500745
```

The script prints one JSON row per variant. To rerun one table row, append its
`--case` and `--variant` values to `bash docs/token-cost/session-setup-probes/run.sh`.
For Claude, it passes `-p`, `--output-format json`, `--no-session-persistence`,
`--max-budget-usd`, the tower name, and the tower sidecar `--add-dir` for an
implementor. It sums `input_tokens`, `cache_read_input_tokens`, and
`cache_creation_input_tokens`. Codex gets `exec --sandbox danger-full-access`,
the tower state `--add-dir`, and `--json`; the script reads `input_tokens` in the
first `token_count` event of the new rollout. All removals use Claude flags or
Codex `-c` overrides. The Codex `-c` keys follow the
[configuration reference](https://learn.chatgpt.com/docs/config-file/config-reference).

In the tables, **difference = full input minus variant input**. A negative
difference means the variant used more tokens. Single-removal differences are
observations, not additive component sizes.

## Claude implementor: user settings have the largest observed effect

| Variant (`--case claude-implementor`) | Added flags | Model | First-call input | Difference |
| --- | --- | --- | ---: | ---: |
| `--variant full` | none | Sonnet 5.5 | 41,692 | 0 |
| `--variant mcp` | `--strict-mcp-config` | Sonnet 5.5 | 35,344 | 6,348 |
| `--variant skills` | `--disable-slash-commands` | Sonnet 5.5 | 37,883 | 3,809 |
| `--variant user-settings` | `--setting-sources project,local` | Opus 5.5 | 24,698 | 16,994 |
| `--variant combined` | all three flags above | Opus 5.5 | 27,963 | 13,729 |

The combined row retains the system prompt, built-in tools, instruction files
and other setup. The full input is 41,692. The combined input plus the three
single-removal differences is 55,114, a gap of **-13,422**. The removals overlap.
The user-settings variant also changed the default model, so its difference
cannot be assigned only to user plugins and hooks.

## Claude orchestrator: the same removals overlap

| Variant (`--case claude-orchestrator`) | Added flags | Model | First-call input | Difference |
| --- | --- | --- | ---: | ---: |
| `--variant full` | none | Opus 5.5 | 43,018 | 0 |
| `--variant mcp` | `--strict-mcp-config` | Opus 5.5 | 35,160 | 7,858 |
| `--variant skills` | `--disable-slash-commands` | Opus 5.5 | 36,952 | 6,066 |
| `--variant user-settings` | `--setting-sources project,local` | Opus 5.5 | 24,393 | 18,625 |
| `--variant combined` | all three flags above | Opus 5.5 | 27,658 | 15,360 |

The combined row retains the system prompt, built-in tools, instruction files
and other setup. Combined input plus the three differences is 60,207, compared
with 43,018 full input. The **-17,189** gap comes from overlapping removals and
run variance. Even with a fixed model, the rows do not isolate independent parts.

## Codex implementor: automatic skill instructions dominate

| Variant (`--case codex-implementor`) | Run-only override | Model | First-call input | Difference |
| --- | --- | --- | ---: | ---: |
| `--variant full` | none | GPT-6.2 Sol | 31,327 | 0 |
| `--variant instructions` | `-c project_doc_max_bytes=0` | GPT-6.2 Sol | 31,336 | -9 |
| `--variant mcp` | `-c mcp_servers.<enabled>.enabled=false` for each configured server | GPT-6.2 Sol | 31,425 | -98 |
| `--variant skills` | `-c skills.include_instructions=false` | GPT-6.2 Sol | 20,593 | 10,734 |
| `--variant tower-plugin` | `-c plugins.<tower>.enabled=false` | GPT-6.2 Sol | 31,525 | -198 |
| `--variant owner-plugins` | `-c plugins.<enabled>.enabled=false` for other plugins | GPT-6.2 Sol | 31,346 | -19 |

The script derives the per-server and per-plugin keys at run time and never
prints their names. One quoted server key needed an inline table override with
a disabled placeholder transport. The negative differences are smaller than the
198-token spread between the full and tower-plugin rows. No project instruction
file exists in this checkout, so `project_doc_max_bytes=0` had little to remove.
The skills override disables automatic skills instructions; it does not prove
that every skill or plugin stops loading.

## Ownership and limits

| Part | Owner | What this probe isolates |
| --- | --- | --- |
| Task prompt and launch `--add-dir` | tower | The task prompt was replaced. The directory flags stayed in every full run; their size is unmeasured. |
| tower plugin skills and hooks | tower | The Codex plugin override showed no saving above run variance. Claude's skills flag also removes owner skills. |
| Other skills, plugins, hooks, and instruction files | owner environment | Claude's user-settings and skills flags overlap. Codex's skills flag isolates automatic instruction text. |
| Configured MCP servers | owner environment | Claude's strict flag and Codex's per-server overrides measure session-level removal. |
| System prompt and built-in tools | owner environment | The Claude combined run retains these with instruction files and other setup; the probe does not split them. |

The tower token-cost spec of 2026-11-26 cites 60K to
92K for fresh real sessions. These probes send only `Reply with OK.` and exclude
the tower dispatch prompt and any work. Their repeated full calls were 41,692
and 43,202 for the Claude implementor, below that range. The first diagnostic
full call was 176,138 input tokens and cost $0.2500745. It exceeds the spec's
range by 84K to 116K. An exact command repeat with the same session name used
41,834 tokens in one turn. The first call's raw per-part record was not kept,
so the measured MCP, skills, and user-settings differences cannot explain its
134,446-token excess over the script's full run. The excess is unexplained;
assigning it to a specific plugin or hook would be unsupported. The older
range covers different dates, prompts, and real work.

The Claude CLI reported $1.832241 for all completed calls in this card,
including the first diagnostic and two repeated full calls. Codex reported tokens
but no USD cost. Its 13 completed diagnostic and measurement calls used 391,989
input and 243 output tokens. At the [highest published GPT-6.2 Sol rate](https://developers.openai.com/api/docs/pricing),
including a 10% regional uplift, those tokens cost at most $5.1903. Claude's
reported cost plus that upper estimate is $7.0226, below the $10 limit. Codex
does not report actual USD billing, so the exact total is unverified.

## Proposal for implementor dispatch

| Dispatch option | Observed saving per first call | Risk and recommendation |
| --- | ---: | --- |
| Claude `--strict-mcp-config` | 6,348 tokens | A card that needs an MCP server loses it. Pass only for cards whose tools stay local. |
| Claude `--disable-slash-commands` | 3,809 tokens | It hides tower's implementor skill and owner commands. Do not pass until dispatch includes the required contract another way. |
| Claude `--setting-sources project,local` | 16,994 tokens | It also changed the implementor model and removed user hooks. Do not pass without a separate model and hook decision. |
| Codex `-c skills.include_instructions=false` | 10,734 tokens | Automatic skill guidance disappears. Try it only when dispatch supplies the tower contract and card needs no other skill. |
| Codex per-server `-c ...enabled=false` | -98 tokens | No measured saving; a card may need a server. Do not add these overrides. |
| Codex per-plugin `-c ...enabled=false` | -198 tower; -19 others | No measured saving; tower role support can disappear. Do not add these overrides. |

These are proposals only. No dispatch, hook, skill, or owner setting changed.
