from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
LEASE_WORKFLOW = ROOT / ".github/workflows/hesabgar-agent-lease-commands.yml"
INTAKE_WORKFLOW = ROOT / ".github/workflows/agent-task-intake.yml"
ADAPTER_WORKFLOW = ROOT / ".github/workflows/hesabgar-agent-adapter.yml"
CENTRAL_SESSION_SHA = "d5e7dd6511f15ce577f261d01675731728b44ad7"
CENTRAL_INTAKE_SHA = "e5494cdad0c3f5b0c8735d5732ebcf22c24adb86"
CENTRAL_SESSION = (
    "majidbusy09-blip/project-control-plane/.github/workflows/"
    "session-delivery-reusable.yml@" + CENTRAL_SESSION_SHA
)
CENTRAL_INTAKE = (
    "majidbusy09-blip/project-control-plane/.github/workflows/"
    "task-intake-reusable.yml@" + CENTRAL_INTAKE_SHA
)


class CentralWorkflowDelegationTests(unittest.TestCase):
    def test_lease_workflow_delegates_verified_sessions_to_central_workflow(self):
        workflow = LEASE_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("outputs:", workflow)
        self.assertIn("session_artifact_name:", workflow)
        self.assertIn("source.get(\"status\") != \"verified\"", workflow)
        self.assertIn("source.get(\"handoff\")", workflow)
        self.assertIn("uses: " + CENTRAL_SESSION, workflow)
        self.assertIn("central_ref: " + CENTRAL_SESSION_SHA, workflow)
        self.assertIn("session-delivery-input.json", workflow)
        self.assertIn("needs['lease-command'].outputs.session_artifact_name", workflow)
        self.assertIn("JET_AI_CONTROL_PLANE_WRITE_TOKEN: ${{ secrets.JET_AI_CONTROL_PLANE_WRITE_TOKEN }}", workflow)
        self.assertIn("path: central-state", workflow)
        state_checkout = workflow.split("name: Checkout central task-inbox state branch", 1)[1].split(chr(10) + "      - name:", 1)[0]
        self.assertIn("persist-credentials: false", state_checkout)
        self.assertNotIn("python -m tools.hesabgar_jet_ai.session_delivery", workflow)
        self.assertIn('json.dumps(source, ensure_ascii=False, sort_keys=True) + "\\n"', workflow)
        self.assertIn('output.write("artifact_name=" + os.environ["ARTIFACT_NAME"] + "\\n")', workflow)

    def test_task_intake_delegates_to_central_fast_forward_only_workflow(self):
        workflow = INTAKE_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("uses: " + CENTRAL_INTAKE, workflow)
        self.assertIn("event_json: ${{ toJSON(github.event) }}", workflow)
        self.assertIn("central_ref: " + CENTRAL_INTAKE_SHA, workflow)
        self.assertIn("persist: true", workflow)
        self.assertNotIn("git merge", workflow)
        self.assertNotIn("git rebase", workflow)

    def test_adapter_ci_uses_the_same_immutable_central_pin(self):
        workflow = ADAPTER_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("ref: " + CENTRAL_SESSION_SHA, workflow)


if __name__ == "__main__":
    unittest.main()
