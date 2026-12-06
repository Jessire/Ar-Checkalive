#!/usr/bin/env python3
"""Tests for the selected-model configuration and relay-state helper."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / "scripts" / "lib" / "model-config.py"


class ModelConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.directory = Path(self.temporary_directory.name)
        self.config_path = self.directory / "models.json"
        self.environment = os.environ.copy()
        self.environment.pop("ANYROUTER_MODELS", None)
        self.environment.pop("MODEL_STATES", None)
        self.environment["MODEL_CONFIG_FILE"] = str(self.config_path)

    def tearDown(self):
        self.temporary_directory.cleanup()

    def run_helper(self, command, environment=None):
        return subprocess.run(
            [sys.executable, str(HELPER), command, str(self.directory)],
            env=environment or self.environment,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_default_list_only_contains_highlighted_models(self):
        environment = self.environment.copy()
        environment["MODEL_CONFIG_FILE"] = str(ROOT / "models.json")
        result = self.run_helper("plan", environment)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            (self.directory / "plan.tsv").read_text(encoding="utf-8"),
            "claude\tclaude-fable-5-2\tprobing\tfalse\n"
            "gemini\tgemini-4-neon\tprobing\tfalse\n"
            "gemini\tgemini-4-carbon\tprobing\tfalse\n",
        )

    def test_json_override_replaces_the_default_configuration(self):
        self.environment["ANYROUTER_MODELS"] = json.dumps({"claude": [], "gpt": ["gpt-test"], "gemini": []})
        result = self.run_helper("plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            (self.directory / "plan.tsv").read_text(encoding="utf-8"),
            "gpt\tgpt-test\tprobing\tfalse\n",
        )

    def test_validate_prints_compact_json_for_github_actions_output(self):
        result = self.run_helper("validate", {
            **self.environment,
            "MODEL_CONFIG_FILE": str(ROOT / "models.json"),
        })
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            json.loads(result.stdout),
            {
                "claude": ["claude-fable-5-2"],
                "gpt": [],
                "gemini": ["gemini-4-neon", "gemini-4-carbon"],
            },
        )
        self.assertNotIn("\n", result.stdout.rstrip("\n"))

    def test_rejects_duplicate_unknown_unsafe_and_wrong_family_models(self):
        invalid_configs = (
            {"claude": ["claude-test", "claude-test"]},
            {"other": ["other-model"]},
            {"gemini": ["gemini-test/slash"]},
            {"claude": ["gemini-test"]},
            {"gpt": "gpt-test"},
        )
        for config in invalid_configs:
            with self.subTest(config=config):
                self.environment["ANYROUTER_MODELS"] = json.dumps(config)
                result = self.run_helper("plan")
                self.assertEqual(result.returncode, 2)
                self.assertNotIn("gpt-test", result.stderr)

    def test_preserves_each_selected_models_relay_state(self):
        self.environment["ANYROUTER_MODELS"] = json.dumps({"claude": ["claude-test"], "gemini": ["gemini-test"]})
        self.environment["MODEL_STATES"] = json.dumps([
            {"protocol": "claude", "model": "claude-test", "phase": "keepalive", "notified": True},
        ])
        result = self.run_helper("plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            (self.directory / "plan.tsv").read_text(encoding="utf-8"),
            "claude\tclaude-test\tkeepalive\ttrue\n"
            "gemini\tgemini-test\tprobing\tfalse\n",
        )

    def test_snapshot_stops_only_after_every_selected_model_finishes(self):
        self.environment["ANYROUTER_MODELS"] = json.dumps({"claude": ["claude-test"], "gemini": ["gemini-test"]})
        self.assertEqual(self.run_helper("plan").returncode, 0)
        (self.directory / "0.state").write_text("phase=done\nmodel=claude-test\nnotified=true\n", encoding="utf-8")
        (self.directory / "1.state").write_text("phase=keepalive\nmodel=gemini-test\nnotified=true\n", encoding="utf-8")
        active = self.run_helper("snapshot")
        self.assertEqual(active.returncode, 0, active.stderr)
        states = json.loads(active.stdout)
        self.assertEqual([state["model"] for state in states], ["claude-test", "gemini-test"])
        (self.directory / "1.state").write_text("phase=config_error\nmodel=gemini-test\nnotified=false\n", encoding="utf-8")
        finished = self.run_helper("snapshot")
        self.assertEqual(finished.returncode, 3, finished.stderr)

    def test_snapshot_rejects_state_for_the_wrong_model(self):
        self.environment["ANYROUTER_MODELS"] = json.dumps({"claude": ["claude-test"]})
        self.assertEqual(self.run_helper("plan").returncode, 0)
        (self.directory / "0.state").write_text("phase=probing\nmodel=claude-other\nnotified=false\n", encoding="utf-8")
        result = self.run_helper("snapshot")
        self.assertEqual(result.returncode, 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
