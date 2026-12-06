from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
LEASE_WORKFLOW = ROOT / ".github/workflows/hesabgar-agent-lease-commands.yml"
INTAKE_WORKFLOW = ROOT / ".github/workflows/agent-task-intake.yml"
ADAPTER_WORKFLOW = ROOT / ".github/workflows/hesabgar-agent-adapter.yml"
CENTRAL_SESSION_SHA = "1bfa76c566577f035aec0cb40f42c94c33251822"
PUBLIC_INTAKE_SHA = "6975c36717684883313268a060d42a3cb946b5a2"
CENTRAL_SESSION = (
    "majidbusy09-blip/jetconfig-vpn/.github/workflows/"
    "session-delivery-gateway.yml@" + "6975c36717684883313268a060d42a3cb946b5a2"
)
PUBLIC_INTAKE = (
    "majidbusy09-blip/jetconfig-vpn/.github/workflows/"
    "agent-task-intake-reusable.yml@" + PUBLIC_INTAKE_SHA
)


class CentralWorkflowDelegationTests(unittest.TestCase):
    def test_lease_workflow_delegates_verified_sessions_to_public_gateway(self):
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

    def test_task_intake_uses_the_public_gateway_at_an_immutable_commit(self):
        workflow = INTAKE_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("uses: " + PUBLIC_INTAKE, workflow)
        self.assertIn("issues:", workflow)
        self.assertIn("types: [labeled, edited]", workflow)
        self.assertIn("JET_AI_CONTROL_PLANE_WRITE_TOKEN: ${{ secrets.JET_AI_CONTROL_PLANE_WRITE_TOKEN }}", workflow)
        self.assertNotIn("project-control-plane/.github/workflows/task-intake-reusable.yml@", workflow)
        self.assertNotIn("event_json:", workflow)
        self.assertNotIn("git merge", workflow)
        self.assertNotIn("git rebase", workflow)

    def test_adapter_ci_uses_the_same_immutable_central_pin(self):
        workflow = ADAPTER_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("ref: " + CENTRAL_SESSION_SHA, workflow)


if __name__ == "__main__":
    unittest.main()
