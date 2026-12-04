from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent


class KnowledgeBaseSyncTests(unittest.TestCase):
    def test_game_copy_matches_python_knowledge_base(self) -> None:
        # The browser build cannot read files outside godot_project/, so the
        # in-game coach (CoachingAgent.gd) ships its own copy of the tips.
        python_tips = (REPO_ROOT / "coaching" / "knowledge" / "tips.md").read_text(encoding="utf-8")
        game_tips = (REPO_ROOT / "godot_project" / "coaching" / "tips.md").read_text(encoding="utf-8")
        self.assertEqual(
            python_tips.replace("\r\n", "\n"),
            game_tips.replace("\r\n", "\n"),
            "Copy coaching/knowledge/tips.md to godot_project/coaching/tips.md",
        )


if __name__ == "__main__":
    unittest.main()
