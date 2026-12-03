"""Post-session coaching: turn a Godot gameplay log into a coaching report.

Pipeline:
1. Compute session metrics with ``training/evaluate_gameplay_logs.py``.
2. Map them to player-perspective coaching stats (hit rate, win rate, ...).
3. Build event windows so per-moment signals (misses, early damage) count.
4. Run the retrieval-grounded agent in ``coaching/agent_workflow.py``.

Usage:
    python coaching/run_session_coach.py --input path/to/gameplay_log.jsonl
"""

from __future__ import annotations

import argparse
import json
import pathlib
import sys
from typing import Any

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from coaching.agent_workflow import generate_coaching_feedback  # noqa: E402
from coaching.build_event_windows import build_event_windows  # noqa: E402
from training.evaluate_gameplay_logs import parse_jsonl, summarize_events  # noqa: E402


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate post-session coaching from a gameplay log.")
    parser.add_argument("--input", required=True, help="Gameplay-log JSONL file.")
    parser.add_argument(
        "--output",
        default=None,
        help="Output JSON path. Defaults to <input stem>_coaching.json next to the input.",
    )
    parser.add_argument("--top-k", type=int, default=3, help="Number of knowledge-base tips to retrieve.")
    parser.add_argument("--window-sec", type=float, default=3.0, help="Half-width of each event window.")
    return parser.parse_args(argv)


def coaching_stats_from_metrics(metrics: dict[str, Any]) -> dict[str, Any]:
    """Convert evaluator metrics (enemy-centric) into the player-centric stats the coach expects."""
    player = metrics.get("player_skill", {})
    enemy_wins = int(metrics.get("enemy_wins", 0))
    enemy_losses = int(metrics.get("enemy_losses", 0))
    decided_rounds = enemy_wins + enemy_losses
    flags = metrics.get("human_likeness", {}).get("flags", {})
    return {
        "hit_rate": float(player.get("hit_rate", 0.0)),
        # Rounds the player won out of rounds with a winner (timeouts excluded).
        "win_rate": (enemy_losses / decided_rounds) if decided_rounds else 0.0,
        "enemy_hit_rate": float(metrics.get("enemy_hit_rate", 0.0)),
        "damage_differential": int(player.get("damage_diff", 0)),
        "survival_time_sec": float(player.get("survival_time_mean_sec", 0.0)),
        "damage_taken": int(player.get("damage_taken", 0)),
        "reaction_delay_violation": bool(flags.get("reaction_delay_violation", False)),
        "round_count": int(metrics.get("round_count", 0)),
        "timeout_rounds": int(metrics.get("timeout_rounds", 0)),
        "kills": int(player.get("kills", 0)),
        "deaths": int(player.get("deaths", 0)),
    }


def coach_session(
    events: list[dict[str, Any]],
    top_k: int = 3,
    window_sec: float = 3.0,
) -> dict[str, Any]:
    metrics = summarize_events(events)
    stats = coaching_stats_from_metrics(metrics)
    windows = build_event_windows(events, window_sec)
    feedback = generate_coaching_feedback(stats, windows, top_k=top_k)
    return {
        "session_stats": stats,
        "event_window_count": len(windows),
        "player_trend": metrics.get("player_skill", {}).get("recent_trend", "unknown"),
        "coaching": feedback,
    }


def format_report(report: dict[str, Any]) -> str:
    stats = report["session_stats"]
    coaching = report["coaching"]
    lines = [
        f"Session: {stats['round_count']} rounds, {stats['kills']} kills / {stats['deaths']} deaths, "
        f"hit rate {stats['hit_rate']:.0%}",
        "",
        coaching["summary"],
        "",
        "Action items:",
    ]
    for item in coaching["action_items"]:
        lines.append(f"  [{item['priority']}] {item['tip']}")
        lines.append(f"         why: {item['signal_reason']}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    input_path = pathlib.Path(args.input)
    if not input_path.is_file():
        raise SystemExit(f"Gameplay log not found: {input_path}")

    report = coach_session(parse_jsonl(input_path), top_k=args.top_k, window_sec=args.window_sec)
    report["source_log"] = str(input_path)

    output_path = (
        pathlib.Path(args.output)
        if args.output
        else input_path.with_name(f"{input_path.stem}_coaching.json")
    )
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(report, indent=2), encoding="utf-8")

    print(format_report(report))
    print(f"\nWrote coaching report to {output_path}")


if __name__ == "__main__":
    main()
