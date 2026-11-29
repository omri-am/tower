# Claude Code compaction at a set window

Measured on 2026-11-29 with `claude --version` reporting `2.1.319 (Claude Code)`.
The probe used `claude -p --output-format json --model sonnet` (Sonnet 5.5),
fixed session IDs, `--resume` for later calls, and no tools. It supplied repeated
public-domain prompt text on stdin. Each call passed `--max-budget-usd`.
The [reproducible probe](compact-limit-probes/) used temporary settings and hooks.

| Question | Verdict | Transcript evidence |
| --- | --- | --- |
| 1. Does a set window compact automatically? | **Yes, in `-p` mode.** | The 100K run has a `system/compact_boundary` line with `"trigger":"auto","preTokens":75029,"postTokens":16009`. The 200K run has `"trigger":"auto","preTokens":170382,"postTokens":16123`. |
| 2. Which control wins? | **Environment, then flag, then setting.** | With setting 200000 and flag 100000, the first boundary was at 75029. With setting 100000, flag 100000, and environment 200000, it was at 170382. Both runs used the same 60,000-character prompt chunks. |
| 3. Does `PreCompact` stdout affect the summary? | **Yes.** | The first `user` summary line after the 100K `compact_boundary` contains `MARK-PRE-0a492d93c7b6`. The post-compaction answer repeats it. The 200K summary and answer contain `MARK-PRE-75a727807e59`. |
| 4. Does `SessionStart` with matcher `compact` reach the model? | **Yes.** | After the 100K boundary, an `attachment` line and an `api-request-blob` system line contain `MARK-POST-3db435b911d9`. The next answer repeats it. The 200K run does the same for `MARK-POST-f4e165acfd25`. The post marker is absent from the compact summary itself. |
| 5. What does one compaction cost? | **Partly observable.** | The boundary has token counts but no separate compaction usage line. The JSON result for the call that compacted includes the following model-response usage and a session-cost increase. Its cost includes compaction, so the summary's separate cost cannot be isolated. |

`preTokens` is lower than the configured window in both measured runs. Claude Code
compacted before it processed the next roughly 19K-token prompt. These results
show an automatic threshold, not an exact hard cap at 100K or 200K.

The usage fields below are `input_tokens`, `cache_creation_input_tokens`,
`cache_read_input_tokens`, and `output_tokens`, in that order. Cost is the increase
in `total_cost_usd` between resumed JSON results, not the sum of those cumulative
results.

| Window and call | Usage | Cost increase (USD) |
| --- | --- | ---: |
| 100K, call 4 before compaction | `2 / 19135 / 40862 / 4` | 0.0806702 |
| 100K, call 5 with compaction | `2 / 20715 / 2059 / 4` | 0.1039671 |
| 100K, first call after compaction | `2 / 437 / 22387 / 105` | 0.0050407 |
| 200K, call 9 before compaction | `2 / 19135 / 136215 / 4` | 0.0902055 |
| 200K, call 10 with compaction | `2 / 22303 / 649 / 4` | 0.1214174 |
| 200K, first call after compaction | `2 / 438 / 22564 / 57` | 0.0045824 |

The four sessions from the coarse trial and the smaller-chunk runs are
`3cecb66c-ff0e-4938-aaad-7853fe6fe8ad`,
`04c1635d-17ff-4ea3-8da3-eac2cc2bde2f`,
`dc737949-f9b6-4f09-848c-6f8b8000e902`, and
`a13867ef-4fbd-4614-8c00-a2902e304336`. The corrected final run used
`99609d12-809b-48a1-beef-8a8417e323d1` and
`9293296c-cfb0-4295-a7e5-9b2147f270e5`.
The coarse trial used prompts large enough to cross both windows in one call,
so it does not establish precedence. All six sessions cost **$3.9147814** in
reported cumulative session cost, below the $15 limit.

No settings file was edited by the probe. Its hook definitions existed only in
temporary `--settings` files. A modification-time check also found runtime
cache updates and unrelated session transcripts during the probe interval.
Other Claude sessions were active, so this check cannot assign those changes
to the probe or confirm that only its six transcripts changed.

The [model configuration reference](https://code.claude.com/docs/en/model-config#set-the-auto-compact-window)
documents the window controls and their priority. The
[hooks reference](https://code.claude.com/docs/en/hooks#precompact) states that
`PreCompact` stdout gives summary instructions. It also lists `compact` as a
[`SessionStart` matcher](https://code.claude.com/docs/en/hooks#sessionstart).

## What K3 should do

Set `CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000` in the Claude orchestrator's launch
environment. This control won over both `--autocompact` and `autoCompactWindow`
in the measured run. Do not use the status line's percentage as the trigger
indicator; the [documentation](https://code.claude.com/docs/en/model-config#set-the-auto-compact-window)
says it still uses the model's full context window.

For the compaction summary, a `PreCompact` command can print concise state to
keep, as the probe command `printf 'Keep MARK-PRE-... in the compact summary.'`
did. The existing `SessionStart` command in `hooks/hooks.json` already matches
`compact`; its stdout can supply fresh context after compaction, as the probe's
`printf 'After compaction, remember MARK-POST-...'` did. K3 must choose the
actual tower state these commands emit. The surprising result is that the
100K window compacted at 75K `preTokens` with 19K-token incoming chunks.
