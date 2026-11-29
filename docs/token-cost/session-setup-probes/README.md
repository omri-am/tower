# Session setup probes

Run all three session kinds and all variants from a T101 worktree:

```sh
bash docs/token-cost/session-setup-probes/run.sh
```

Use `--case` and `--variant` to rerun one row. The script prints only category names,
token counts, model names, and Claude-reported cost. It reads the owner's Codex
configuration to build `-c` overrides for enabled MCP servers and plugins, without
printing their names or values. A quoted server key uses a disabled placeholder
transport, so no private URL enters process arguments. The script changes no
configuration file. Codex writes its
normal rollout under its session directory. The script reads the first `token_count`
event from that rollout.

The default is three fresh runs per variant. The script reports the median,
range, and each input count. Use `--repeats 2` when combining two new runs with
an earlier run of the same command.

Codex does not report USD cost. The script estimates its usage at the published
GPT-6 Sol Standard rate with a 10% regional uplift. It stops when that estimate
and Claude's reported spend reach $10. It cannot cap a Codex call before that
call completes or verify the account's actual billing tier. Pass
`--prior-spend-usd` and `--prior-codex-estimate-usd` to include earlier calls
in the limit. Each Claude call has `--max-budget-usd` at most $1.20.
