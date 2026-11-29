# Session setup probes

Run all three session kinds and all variants from a T101 worktree:

```sh
bash docs/token-cost/session-setup-probes/run.sh
```

Use `--case` and `--variant` to rerun one row. The script prints only category names,
token counts, model names, and Claude-reported cost. It reads the owner's Codex
configuration to build `-c` overrides for enabled MCP servers and plugins, without
printing their names or values. It changes no configuration file. Codex writes its
normal rollout under its session directory. The script reads the first `token_count`
event from that rollout.

The run reserves $2 of the $10 limit for Codex, whose CLI does not report USD cost.
Pass `--prior-spend-usd` to include earlier Claude probes in the $8 Claude cap.
Each Claude call also has `--max-budget-usd` at most $1.20.
