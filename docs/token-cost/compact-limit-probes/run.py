#!/usr/bin/env python3
"""Probe Claude Code compaction with disposable settings and bounded API spend."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid


BUDGET_USD = 15.0
BUDGET_RESERVE_USD = 3.0
PREVIOUS_SPEND_USD = float(os.environ.get("PROBE_PREVIOUS_SPEND_USD", "0"))
FILLER = ("Call me Ishmael. Some years ago, never mind how long precisely, "
          "having little or no money in my purse, and nothing particular to interest me on shore. ")


def transcript(session_id):
    matches = list((Path.home() / ".claude" / "projects").rglob(session_id + ".jsonl"))
    if len(matches) != 1:
        raise RuntimeError(f"Expected one transcript for {session_id}; found {len(matches)}")
    return [json.loads(line) for line in matches[0].read_text().splitlines()]


def boundaries(session_id):
    return [record for record in transcript(session_id)
            if record.get("type") == "system" and record.get("subtype") == "compact_boundary"]


def run_call(session_id, settings, flags, prompt, remaining, first=False, env_window=None):
    budget = min(3.0, remaining - BUDGET_RESERVE_USD)
    if budget <= 0:
        raise RuntimeError(f"Probe budget reserve reached; session {session_id}")
    command = ["claude", "-p", "--output-format", "json", "--model", "sonnet",
               "--tools", "", "--permission-prompts", "none", "--settings", str(settings),
               "--setting-sources", "", "--max-budget-usd", str(budget)]
    if flags:
        command.extend(["--autocompact", str(flags)])
    command.extend(["--session-id" if first else "--resume", session_id])
    env = os.environ.copy()
    env.pop("CLAUDE_CODE_AUTO_COMPACT_WINDOW", None)
    if env_window:
        env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = str(env_window)
    result = subprocess.run(command, input=prompt, text=True, capture_output=True,
                            cwd=settings.parent, env=env, timeout=360)
    if result.returncode:
        try:
            costs = [record["totalCostUSD"] for record in transcript(session_id)
                     if record.get("type") == "cost-state"]
            session_cost = costs[-1] if costs else "unknown"
        except RuntimeError:
            session_cost = "unknown"
        raise RuntimeError(f"claude exited {result.returncode}; session {session_id}; "
                           f"transcript session cost {session_cost}: {result.stderr[-500:]}")
    payload = json.loads(result.stdout)
    usage = payload.get("usage") or {}
    return {"session_cost_usd": payload["total_cost_usd"],
            "usage": {key: usage.get(key) for key in
                      ("input_tokens", "cache_creation_input_tokens",
                       "cache_read_input_tokens", "output_tokens")},
            "result": payload.get("result", ""),
            "is_error": payload.get("is_error", False)}


def settings_file(directory, setting_window, pre_marker, post_marker):
    path = directory / "settings.json"
    data = {"autoCompactWindow": setting_window, "hooks": {
        "PreCompact": [{"matcher": "auto|manual", "hooks": [{"type": "command",
            "command": f"printf 'Keep {pre_marker} in the compact summary.'"}]}],
        "SessionStart": [{"matcher": "compact", "hooks": [{"type": "command",
            "command": f"printf 'After compaction, remember {post_marker}.'"}]}]}}
    path.write_text(json.dumps(data))
    return path


def probe(name, setting_window, flag_window, env_window, total):
    session_id = str(uuid.uuid4())
    pre_marker = "MARK-PRE-" + uuid.uuid4().hex[:12]
    post_marker = "MARK-POST-" + uuid.uuid4().hex[:12]
    with tempfile.TemporaryDirectory(prefix="tower-compact-probe-") as temporary:
        settings = settings_file(Path(temporary), setting_window, pre_marker, post_marker)
        print(json.dumps({"run": name, "session_id": session_id}), flush=True)
        calls = []
        previous_session_cost = 0.0

        def record_call(number, call):
            nonlocal total, previous_session_cost
            session_cost = call.pop("session_cost_usd")
            if session_cost < previous_session_cost:
                raise RuntimeError("Claude session cost decreased across resumed calls")
            call["cost_usd"] = round(session_cost - previous_session_cost, 9)
            previous_session_cost = session_cost
            total += call["cost_usd"]
            entry = {"number": number, **call}
            calls.append(entry)
            print(json.dumps({"run": name, "call": entry, "total_usd": total}), flush=True)

        # This public-domain sentence is supplied as user prompt text, never as tool output.
        filler = (FILLER * 500)[:60000]
        for number in range(1, 17):
            prompt = ("Read this text. Reply with only OK.\n" + filler) if number > 1 else "Reply with only OK."
            call = run_call(session_id, settings, flag_window, prompt,
                            BUDGET_USD - total, first=number == 1, env_window=env_window)
            record_call(number, call)
            if call["is_error"]:
                raise RuntimeError("Claude reported an error; probe stopped")
            if boundaries(session_id):
                break
        before_compact = boundaries(session_id)
        if not before_compact:
            call = run_call(session_id, settings, flag_window, "/compact", BUDGET_USD - total,
                            env_window=env_window)
            record_call("manual compact", call)
            if call["is_error"]:
                raise RuntimeError("Claude reported an error; probe stopped")
        if boundaries(session_id):
            call = run_call(session_id, settings, flag_window,
                            "Repeat any MARK-PRE and MARK-POST marker you were given.",
                            BUDGET_USD - total, env_window=env_window)
            record_call("after compact", call)
            if call["is_error"]:
                raise RuntimeError("Claude reported an error; probe stopped")
        records = transcript(session_id)
        summary = "\n".join(json.dumps(record) for record in records
                            if record.get("type") == "user" and "compact" in json.dumps(record).lower())
        report = {"run": name, "session_id": session_id, "setting": setting_window,
                  "flag": flag_window, "environment": env_window, "calls": calls,
                  "automatic": bool(before_compact),
                  "compact_boundaries": [{key: record.get("compactMetadata", {}).get(key)
                                          for key in ("trigger", "preTokens", "postTokens")}
                                         for record in boundaries(session_id)],
                  "pre_marker": pre_marker, "post_marker": post_marker,
                  "pre_in_summary": pre_marker in summary, "post_in_summary": post_marker in summary,
                  "total_usd": total}
        print(json.dumps(report, indent=2), flush=True)
    return total


def main():
    total = probe("flag-over-setting", 200000, 100000, None, PREVIOUS_SPEND_USD)
    total = probe("environment-over-flag-and-setting", 100000, 100000, 200000, total)
    print(json.dumps({"probe_total_usd": total}), flush=True)


if __name__ == "__main__":
    main()
