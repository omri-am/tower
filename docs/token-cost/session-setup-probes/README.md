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

Codex does not report USD cost. The script bounds its observed usage with the
highest published GPT-6.2 Sol rate and a 10% regional uplift. It stops if the
model changes or the observed bound reaches $10. It cannot cap a Codex call
before that call completes. Pass `--prior-spend-usd` to include earlier Claude
probes in the limit. Each Claude call has `--max-budget-usd` at most $1.20.
