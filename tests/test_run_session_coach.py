from __future__ import annotations

import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path

from coaching.agent_workflow import extract_window_signals
from coaching.build_event_windows import build_event_windows
from coaching.run_session_coach import coach_session, coaching_stats_from_metrics, main

# Realistic Unix-epoch timestamps, as the Godot logger writes them.
T0 = 1_780_000_000_000.0


def _event(index: int, event_type: str, offset_sec: float, **payload: object) -> dict[str, object]:
    return {
        "run_id": "run_test",
        "event_index": index,
        "event_type": event_type,
        "unix_time_msec": T0 + offset_sec * 1000.0,
        "payload": payload,
    }


def _losing_session() -> list[dict[str, object]]:
    """Two rounds: player misses a lot, takes damage early, and dies both times."""
    events: list[dict[str, object]] = []
    i = 0
    for round_index, start in ((0, 0.0), (1, 30.0)):
        events.append(_event(i := i + 1, "round_started", start, round_index=round_index))
        for k in range(4):
            events.append(_event(i := i + 1, "shot_missed", start + 1.0 + k * 0.3, round_index=round_index, shooter_id="player"))
        events.append(_event(i := i + 1, "shot_hit", start + 2.5, round_index=round_index, shooter_id="player"))
        events.append(_event(i := i + 1, "actor_damaged", start + 2.5, round_index=round_index, actor_id="enemy", source_id="player", amount=20))
        for k in range(3):
            events.append(_event(i := i + 1, "shot_hit", start + 3.0 + k, round_index=round_index, shooter_id="enemy"))
            events.append(_event(i := i + 1, "actor_damaged", start + 3.0 + k, round_index=round_index, actor_id="player", source_id="enemy", amount=34))
        events.append(_event(i := i + 1, "round_ended", start + 6.0, round_index=round_index, killer_id="enemy", dead_actor_id="player", end_reason="death"))
    return events


class SessionCoachTests(unittest.TestCase):
    def test_stats_are_player_centric(self) -> None:
        stats = coaching_stats_from_metrics(
            {
                "enemy_wins": 1,
                "enemy_losses": 3,
                "enemy_hit_rate": 0.4,
                "round_count": 5,
                "timeout_rounds": 1,
                "player_skill": {
                    "hit_rate": 0.5,
                    "damage_diff": 120,
                    "survival_time_mean_sec": 22.0,
                    "damage_taken": 80,
                    "kills": 3,
                    "deaths": 1,
                },
                "human_likeness": {"flags": {"reaction_delay_violation": True}},
            }
        )

        self.assertAlmostEqual(stats["win_rate"], 0.75)
        self.assertAlmostEqual(stats["hit_rate"], 0.5)
        self.assertEqual(stats["damage_differential"], 120)
        self.assertTrue(stats["reaction_delay_violation"])

    def test_stats_handle_empty_metrics(self) -> None:
        stats = coaching_stats_from_metrics({})

        self.assertEqual(stats["win_rate"], 0.0)
        self.assertEqual(stats["round_count"], 0)

    def test_windows_carry_round_relative_time(self) -> None:
        windows = build_event_windows(_losing_session())

        first_miss = next(w for w in windows if w["center_event_type"] == "shot_missed")
        self.assertAlmostEqual(first_miss["round_time_sec"], 1.0)

    def test_early_damage_detected_with_epoch_timestamps(self) -> None:
        signals = extract_window_signals(build_event_windows(_losing_session()))

        self.assertEqual(signals["rounds_with_early_death"], [0, 1])

    def test_late_damage_is_not_early(self) -> None:
        events = [
            _event(1, "round_started", 0.0, round_index=0),
            _event(2, "actor_damaged", 20.0, round_index=0, actor_id="player", source_id="enemy", amount=10),
        ]

        signals = extract_window_signals(build_event_windows(events))

        self.assertEqual(signals["rounds_with_early_death"], [])

    def test_coach_session_flags_weaknesses(self) -> None:
        report = coach_session(_losing_session(), top_k=3)

        stats = report["session_stats"]
        self.assertEqual(stats["round_count"], 2)
        self.assertEqual(stats["deaths"], 2)
        self.assertEqual(stats["win_rate"], 0.0)
        self.assertAlmostEqual(stats["hit_rate"], 0.2)

        coaching = report["coaching"]
        self.assertIn("low hit rate", coaching["retrieval_query"])
        self.assertTrue(any(item["priority"] == "high" for item in coaching["action_items"]))
        self.assertTrue(all(item["tip"] for item in coaching["action_items"]))
        self.assertIn("took damage early", coaching["summary"])
        tips = [item["tip"] for item in coaching["action_items"]]
        self.assertEqual(len(tips), len(set(tips)))
        accuracy = next(item for item in coaching["action_items"] if item["signal"] == "accuracy")
        self.assertRegex(accuracy["tip"].lower(), "aim|crosshair|burst|recoil")

    def test_cli_writes_report(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            log_path = Path(tmp) / "gameplay_log.jsonl"
            log_path.write_text("\n".join(json.dumps(e) for e in _losing_session()), encoding="utf-8")

            with contextlib.redirect_stdout(io.StringIO()) as out:
                main(["--input", str(log_path)])

            report_path = Path(tmp) / "gameplay_log_coaching.json"
            report = json.loads(report_path.read_text(encoding="utf-8"))
            self.assertEqual(report["source_log"], str(log_path))
            self.assertIn("Action items:", out.getvalue())


if __name__ == "__main__":
    unittest.main()
