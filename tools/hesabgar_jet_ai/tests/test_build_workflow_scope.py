from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
WORKFLOW = ROOT / ".github/workflows/build.yml"


class BuildWorkflowScopeTests(unittest.TestCase):
    def test_push_build_is_limited_to_application_and_packaging_inputs(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        push = workflow.split("  push:", 1)[1].split("  workflow_dispatch:", 1)[0]
        self.assertIn("paths:", push)
        for pattern in (
            '"lib/**"', '"assets/**"', '"tool/**"', '"android/**"',
            '"pubspec.yaml"', '"pubspec.lock"',
        ):
            with self.subTest(pattern=pattern):
                self.assertIn(pattern, push)
        self.assertNotIn(".github/workflows", push)
        self.assertNotIn('"test/**"', push)
        self.assertNotIn('"docs/**"', push)

    def test_manual_build_and_explicit_release_approval_remain_available(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("  workflow_dispatch:", workflow)
        self.assertIn("publish_release:", workflow)
        self.assertIn(
            "if: github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main' "
            "&& inputs.publish_release == true && needs.build.outputs.release_signed == 'true'",
            workflow,
        )


if __name__ == "__main__":
    unittest.main()
