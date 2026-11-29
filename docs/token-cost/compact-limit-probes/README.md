# Claude Code compact window probe

Run `bash docs/token-cost/compact-limit-probes/run.sh` from the repository root.
The script creates settings and hook commands in a temporary directory. It sends
public-domain prompt text to headless Claude Code, prints session IDs, usage and
compact boundaries, and reserves $3 before each new call under the $15 budget.
The session transcripts remain in Claude Code's normal transcript directory.
For a repeat within the same $15 experiment, set `PROBE_PREVIOUS_SPEND_USD` to
the amount already spent.
Claude Code's client-side cost estimate can pass `--max-budget-usd` on one call,
so the reserve is protection, not an absolute billing limit.
