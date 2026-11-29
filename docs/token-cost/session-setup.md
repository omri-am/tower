# Fixed setup of new tower sessions

Measured on 2026-11-29 with Claude Code 2.1.319 and Codex CLI 0.172.0. The
[probe](session-setup-probes/README.md) replaced each task prompt with `Reply with OK.`
and made no tool call. The Claude implementor and Codex implementor ran in the T101
worktree. The Claude orchestrator ran in the main checkout. The implementor launch
arguments came from `lib/tower-dispatch.sh:9-13,182-214`; the orchestrator used
`bin/tower-orchestrate` and the card's corrected `--model claude-opus-5-5`.

Run three fresh samples of every variant with:

```sh
bash docs/token-cost/session-setup-probes/run.sh
```

The script prints each input sample, its median, and its range. To rerun one table row, append its
`--case` and `--variant` values to `bash docs/token-cost/session-setup-probes/run.sh`.
The tables combine the first complete probe run with two new repeats per Claude
variant. All three Codex samples use the corrected `--model gpt-6-sol` command.
The corrected repeat commands were:

```sh
bash docs/token-cost/session-setup-probes/run.sh --case codex-implementor --repeats 3 --prior-spend-usd 1.832241
bash docs/token-cost/session-setup-probes/run.sh --case claude-implementor --repeats 2 --prior-spend-usd 1.832241 --prior-codex-estimate-usd 1.841961
bash docs/token-cost/session-setup-probes/run.sh --case claude-orchestrator --repeats 2 --prior-spend-usd 2.423315 --prior-codex-estimate-usd 1.841961
```
For Claude, it passes `-p`, `--output-format json`, `--no-session-persistence`,
`--max-budget-usd`, the tower name, and the tower sidecar `--add-dir` for an
implementor. It sums `input_tokens`, `cache_read_input_tokens`, and
`cache_creation_input_tokens`. Codex gets `exec --sandbox danger-full-access --model gpt-6-sol`,
the tower state `--add-dir`, and `--json`; the script reads `input_tokens` in the
first `token_count` event of the new rollout. All removals use Claude flags or
Codex `-c` overrides. The Codex `-c` keys follow the
[configuration reference](https://learn.chatgpt.com/docs/config-file/config-reference).

In the tables, **difference = full input minus variant input**. A negative
difference means the variant used more tokens. Single-removal differences are
observations, not additive component sizes.

## Claude implementor: user settings have the largest observed effect

| Variant (`--case claude-implementor`) | Added flags | Model | Median input | Range | Difference |
| --- | --- | --- | ---: | ---: | ---: |
| `--variant full` | none | Sonnet 5.5 | 41,849 | 41,692–43,252 | 0 |
| `--variant mcp` | `--strict-mcp-config` | Sonnet 5.5 | 35,394 | 35,344–35,394 | 6,455 |
| `--variant skills` | `--disable-slash-commands` | Sonnet 5.5 | 37,186 | 35,665–37,883 | 4,663 |
| `--variant user-settings` | `--setting-sources project,local` | Opus 5.5 | 24,748 | 24,698–24,748 | 17,101 |
| `--variant combined` | all three flags above | Opus 5.5 | 28,013 | 27,963–28,013 | 13,836 |

The combined row retains the system prompt, built-in tools, instruction files
and other setup. The full median is 41,849. The combined median plus the three
single-removal differences is 56,232, a gap of **-14,383**. The removals overlap.
The user-settings variant also changed the default model, so its difference
cannot be assigned only to user plugins and hooks.

## Claude orchestrator: the same removals overlap

| Variant (`--case claude-orchestrator`) | Added flags | Model | Median input | Range | Difference |
| --- | --- | --- | ---: | ---: | ---: |
| `--variant full` | none | Opus 5.5 | 43,018 | 42,260–43,093 | 0 |
| `--variant mcp` | `--strict-mcp-config` | Opus 5.5 | 35,235 | 35,160–35,235 | 7,783 |
| `--variant skills` | `--disable-slash-commands` | Opus 5.5 | 37,774 | 36,952–37,774 | 5,244 |
| `--variant user-settings` | `--setting-sources project,local` | Opus 5.5 | 24,468 | 24,393–24,468 | 18,550 |
| `--variant combined` | all three flags above | Opus 5.5 | 27,733 | 27,658–27,733 | 15,285 |

The combined row retains the system prompt, built-in tools, instruction files
and other setup. The combined median plus the three differences is 59,310, compared
with 43,018 full median. The **-16,292** gap comes from overlapping removals and
run variance. Even with a fixed model, the rows do not isolate independent parts.

## Codex implementor: automatic skill instructions dominate

| Variant (`--case codex-implementor`) | Run-only override | Model | Median input | Range | Difference |
| --- | --- | --- | ---: | ---: | ---: |
| `--variant full` | none | GPT-6 Sol | 25,902 | 25,702–25,902 | 0 |
| `--variant instructions` | `-c project_doc_max_bytes=0` | GPT-6 Sol | 25,902 | 25,902–25,902 | 0 |
| `--variant mcp` | `-c mcp_servers.<enabled>.enabled=false` for each configured server | GPT-6 Sol | 25,602 | 25,602–25,802 | 300 |
| `--variant skills` | `-c skills.include_instructions=false` | GPT-6 Sol | 18,640 | 18,633–18,661 | 7,262 |
| `--variant tower-plugin` | `-c plugins.<tower>.enabled=false` | GPT-6 Sol | 25,881 | 25,681–25,902 | 21 |
| `--variant owner-plugins` | `-c plugins.<enabled>.enabled=false` for other plugins | GPT-6 Sol | 25,702 | 25,681–25,902 | 200 |

The script derives the per-server and per-plugin keys at run time and never
prints their names. One quoted server key needed an inline table override with
a disabled placeholder transport. The small differences overlap the full run's
200-token range. No project instruction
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

The tower token-cost spec of 2026-11-26 cites 60K to 92K for fresh real
sessions. This probe replaces the tower task prompt with `Reply with OK.` and
does no work. The repeated Claude implementor full calls have a 41,849 median
and 41,692–43,252 range, below the spec's range. The first diagnostic call was
an unexplained outlier: 176,138 input tokens and $0.2500745, at about 13:57
Asia/Jerusalem on 2026-11-29. Its command was:

```sh
claude -p 'Reply with OK.' --output-format json --no-session-persistence \
  --max-budget-usd 0.50 -n tower-probe-implementor \
  --add-dir="$(cd .tower && pwd -P)"
```

The outlier is 84K to 116K above the spec's range and 134,289 above the
repeated full median. A repeat with the same name and a $1.20 cap used 41,834
tokens in one turn.
The first call's per-part record was not kept, so its excess cannot be assigned
to a specific setup part. The older spec includes different dates, prompts,
and real work.

The Claude CLI reported $3.301855 for the card's completed probe calls. Codex
reported no USD cost. Its 13 earlier GPT-6.2 Sol calls used 391,989 input and
243 output tokens. Its 18 corrected GPT-6 Sol calls used 442,901 input and 230
output tokens. At the [published Standard rates](https://developers.openai.com/api/docs/pricing)
and with a 10% regional uplift, the Codex cost estimate is $1.841961. The
reported Claude cost plus that estimate is $5.143816, below $10. The actual
Codex billing tier and total charged amount are unavailable.

## Proposal for implementor dispatch

| Dispatch option | Observed saving per first call | Risk and recommendation |
| --- | ---: | --- |
| Claude `--strict-mcp-config` | 6,455 tokens | A card that needs an MCP server loses it. Pass only for cards whose tools stay local. |
| Claude `--disable-slash-commands` | 4,663 tokens | It hides tower's implementor skill and owner commands. Do not pass until dispatch includes the required contract another way. |
| Claude `--setting-sources project,local` | 17,101 tokens | It also changed the implementor model and removed user hooks. Do not pass without a separate model and hook decision. |
| Codex `-c skills.include_instructions=false` | 7,262 tokens | Automatic skill guidance disappears. Try it only when dispatch supplies the tower contract and card needs no other skill. |
| Codex per-server `-c ...enabled=false` | 300 tokens | Its range overlaps the full run; a card may need a server. Do not add these overrides yet. |
| Codex per-plugin `-c ...enabled=false` | 21 tower; 200 others | Both ranges overlap the full run; tower role support can disappear. Do not add these overrides. |

These are proposals only. No dispatch, hook, skill, or owner setting changed.
