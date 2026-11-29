#!/usr/bin/env python3
"""Measure the first model call with tower's launch arguments."""

import argparse
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys


PROMPT = "Reply with OK."
CLAUDE_VARIANTS = {
    "full": [],
    "mcp": ["--strict-mcp-config"],
    "skills": ["--disable-slash-commands"],
    "user-settings": ["--setting-sources", "project,local"],
    "combined": ["--strict-mcp-config", "--disable-slash-commands", "--setting-sources", "project,local"],
}
CODEX_VARIANTS = ("full", "instructions", "mcp", "skills", "tower-plugin", "owner-plugins")


def command(args, cwd, env=None):
    return subprocess.run(args, cwd=cwd, env=env, input="", text=True, capture_output=True)


def git_value(root, *args):
    result = command(["git", *args], root)
    if result.returncode:
        raise RuntimeError("git could not locate the tower checkout")
    return result.stdout.strip()


def configured_sections(config, group):
    """Read section names and enabled states without copying private settings."""
    sections = []
    current = None
    for line in config.read_text().splitlines():
        match = re.fullmatch(r"\[" + group + r"\.(\"[^\"]+\"|[A-Za-z0-9_-]+)\]", line.strip())
        if line.startswith("["):
            current = {"name": match.group(1), "enabled": True} if match else None
            if current:
                sections.append(current)
        elif current and re.fullmatch(r"\s*enabled\s*=\s*false\s*", line):
            current["enabled"] = False
    return [section["name"] for section in sections if section["enabled"]]


def codex_overrides(config, variant):
    if variant == "instructions":
        return ["-c", "project_doc_max_bytes=0"]
    if variant == "skills":
        return ["-c", "skills.include_instructions=false"]
    if variant == "full":
        return []
    group = "mcp_servers" if variant == "mcp" else "plugins"
    names = configured_sections(config, group)
    if variant == "tower-plugin":
        names = [name for name in names if "tower" in name.lower()]
    elif variant == "owner-plugins":
        names = [name for name in names if "tower" not in name.lower()]
    if not names:
        raise RuntimeError("No enabled components match the " + variant + " variant")
    flags = []
    for name in names:
        key = group + "." + name
        if group == "mcp_servers" and " " in name:
            # Codex 0.172 rejects a dotted override for this quoted server key.
            flags.extend(["-c", key + '={url="http://127.0.0.1:1",enabled=false}'])
        else:
            flags.extend(["-c", key + ".enabled=false"])
    return flags


def codex_first_call(thread_id):
    sessions = Path.home() / ".codex" / "sessions"
    rollouts = list(sessions.glob("**/*" + thread_id + ".jsonl"))
    if len(rollouts) != 1:
        raise RuntimeError("Codex rollout was not found uniquely")
    model = None
    with rollouts[0].open() as stream:
        for line in stream:
            record = json.loads(line)
            payload = record.get("payload", {})
            if record.get("type") == "turn_context":
                model = payload.get("model")
            if record.get("type") == "event_msg" and payload.get("type") == "token_count":
                usage = payload.get("info", {}).get("last_token_usage")
                if usage:
                    return usage["input_tokens"], usage["output_tokens"], model
    raise RuntimeError("Codex rollout has no first token_count usage")


def run_codex(root, state_dir, config, variant):
    args = ["codex", "exec", "--sandbox", "danger-full-access", "--model", "gpt-6-sol",
            "--json", "--add-dir", str(state_dir)]
    args += codex_overrides(config, variant) + [PROMPT]
    env = dict(os.environ, TOWER_TASK="T101", TOWER_ROLE="implementor-T101")
    result = command(args, root, env)
    if result.returncode:
        raise RuntimeError("Codex " + variant + " failed before a usable first call (exit " +
                           str(result.returncode) + ")")
    events = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    starts = [event for event in events if event.get("type") == "thread.started"]
    if len(starts) != 1:
        raise RuntimeError("Codex " + variant + " did not report one new thread")
    completed = [event for event in events if event.get("type") == "turn.completed"]
    if not completed:
        raise RuntimeError("Codex " + variant + " did not complete")
    tokens, output, model = codex_first_call(starts[0]["thread_id"])
    return {"input": tokens, "output": output, "model": model}


def run_claude(root, main, sidecar, kind, variant, budget):
    is_orchestrator = kind == "claude-orchestrator"
    cwd = main if is_orchestrator else root
    name_args = ["--orch"] if is_orchestrator else ["--task", "T101"]
    name = command([str(root / "bin/tower-session-name"), *name_args, "--from", str(main)], root)
    if name.returncode:
        raise RuntimeError("tower-session-name failed")
    args = ["claude", "-p", PROMPT, "--output-format", "json", "--no-session-persistence",
            "--max-budget-usd", str(round(budget, 4)), "-n", name.stdout.strip()]
    if is_orchestrator:
        args += ["--model", "claude-opus-5-5"]
    else:
        args += ["--add-dir=" + str(sidecar)]
    args += CLAUDE_VARIANTS[variant]
    env = dict(os.environ)
    if not is_orchestrator:
        env.update(TOWER_TASK="T101", TOWER_ROLE="implementor-T101")
    result = command(args, cwd, env)
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        raise RuntimeError("Claude " + kind + "/" + variant + " returned no JSON") from None
    if result.returncode or data.get("is_error"):
        raise RuntimeError("Claude " + kind + "/" + variant + " failed: " + str(data.get("terminal_reason")))
    usage = data["usage"]
    return {"input": sum(usage.get(key, 0) for key in
                          ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")),
            "output": usage.get("output_tokens", 0), "cost_usd": data["total_cost_usd"],
            "model": list(data.get("modelUsage", {}))}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--case", choices=["all", "codex-implementor", "claude-implementor", "claude-orchestrator"], default="all")
    parser.add_argument("--variant")
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--prior-spend-usd", type=float, default=0)
    parser.add_argument("--prior-codex-estimate-usd", type=float, default=0)
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("--repeats must be positive")
    if not 0 <= args.prior_spend_usd < 10:
        parser.error("--prior-spend-usd must be at least 0 and below 10")
    if not 0 <= args.prior_codex_estimate_usd < 10:
        parser.error("--prior-codex-estimate-usd must be at least 0 and below 10")
    if args.prior_spend_usd + args.prior_codex_estimate_usd >= 10:
        parser.error("prior measurement cost reaches $10")
    if args.variant:
        if args.case == "all":
            parser.error("--variant requires --case")
        variants = CODEX_VARIANTS if args.case == "codex-implementor" else CLAUDE_VARIANTS
        if args.variant not in variants:
            parser.error("variant is not available for this case")
    root = Path(__file__).resolve().parents[3]
    main_checkout = Path(git_value(root, "worktree", "list", "--porcelain").splitlines()[0].split(" ", 1)[1])
    sidecar = (root / ".tower").resolve()
    state_dir = Path(git_value(root, "rev-parse", "--path-format=absolute", "--git-common-dir")) / "tower"
    config = Path.home() / ".codex" / "config.toml"
    cases = ["codex-implementor", "claude-implementor", "claude-orchestrator"] if args.case == "all" else [args.case]
    spent = args.prior_spend_usd
    codex_estimate = args.prior_codex_estimate_usd
    for kind in cases:
        variants = CODEX_VARIANTS if kind == "codex-implementor" else CLAUDE_VARIANTS
        for variant in variants:
            if args.variant and variant != args.variant:
                continue
            samples = []
            for repeat in range(args.repeats):
                if kind == "codex-implementor":
                    row = run_codex(root, state_dir, config, variant)
                    if row["model"] != "gpt-6-sol":
                        raise RuntimeError("Codex probe used a different model")
                    # GPT-6 Sol Standard list rate with 10% regional uplift.
                    codex_estimate += 1.1 * (row["input"] * 2 + row["output"] * 10) / 1_000_000
                else:
                    remaining = 10.0 - spent - codex_estimate
                    if remaining <= 0:
                        raise RuntimeError("Estimated measurement budget exhausted")
                    row = run_claude(root, main_checkout, sidecar, kind, variant, min(1.2, remaining))
                    spent += row["cost_usd"]
                if spent + codex_estimate >= 10:
                    raise RuntimeError("Estimated measurement budget reached $10")
                samples.append(row)
            inputs = [row["input"] for row in samples]
            print(json.dumps({"kind": kind, "variant": variant, "inputs": inputs,
                              "median_input": statistics.median(inputs),
                              "range": [min(inputs), max(inputs)],
                              "models": sorted({model for row in samples
                                                for model in (row["model"] if isinstance(row["model"], list)
                                                              else [row["model"]])}),
                              "cost_usd": sum(row.get("cost_usd", 0) for row in samples),
                              "output": sum(row.get("output", 0) for row in samples)}), flush=True)
    print(json.dumps({"claude_spend_usd_including_prior": round(spent, 6),
                      "codex_standard_price_estimate_usd": round(codex_estimate, 6)}))


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
