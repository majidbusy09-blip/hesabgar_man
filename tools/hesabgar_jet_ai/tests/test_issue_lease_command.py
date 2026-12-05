"""Issue-comment lease entry-point tests; all transport calls are mocked."""
from __future__ import annotations
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from tools.hesabgar_jet_ai.github_issue_lease_command import (HesabgarIssueLeaseError, build_issue_lease_artifact, _validate_canonical_inbox, _validate_state_snapshot)
from tools.hesabgar_jet_ai.tests.test_lease_adapter import BASE, NOW, binding, lease_result, manifest, task, REPOSITORY_FULL_NAME
from jet_ai_control_plane.project_registry import manifest_digest

def event(body="/jet-agent claim grok aaaaaaaaaaaaaaaa"):
    return {
        "action": "created",
        "repository": {"id": 1423683236, "full_name": REPOSITORY_FULL_NAME,
                       "html_url": "https://github.com/" + REPOSITORY_FULL_NAME, "default_branch": "main"},
        "issue": {"number": 81, "state": "open", "pull_request": None, "title": "Hesabgar task",
                  "html_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/81",
                  "labels": [{"name": "agent-task"}], "body": "<schema-2-task-fixture>"},
        "comment": {"body": body, "author_association": "OWNER", "user": {"login": "owner"}},
    }

class HesabgarIssueLeaseCommandTests(unittest.TestCase):
    def test_registered_manifest_returns_blocked_without_calling_transport(self):
        with (
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.validate_issue_body", return_value=task()),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.resolve_hesabgar_context", return_value=(manifest("registered"), binding())),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.execute_lease_operation") as execute,
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.build_issue_lease_request") as build_request,
        ):
            result = build_issue_lease_artifact(event(), central_root="/trusted/central", state_root="/trusted/state",
                                                token="test-token", base_sha=BASE, now=NOW)
        self.assertEqual(result["status"], "blocked")
        self.assertEqual(result["reason"], "project_not_active")
        self.assertFalse(result["lease_claimed"])
        self.assertFalse(result["model_called"])
        self.assertFalse(result["source_executed"])
        execute.assert_not_called()
        build_request.assert_not_called()

    def test_active_grok_claim_builds_schema3_handoff(self):
        request = {"repository": REPOSITORY_FULL_NAME, "task_id": task()["task_id"],
                   "project_binding": binding(),
                   "command": {"operation": "claim", "owner": "grok", "claim_id": "a" * 16,
                               "duration_minutes": 60}}
        result = lease_result()
        result["owner"] = "grok"
        result["record"]["owner"] = "grok"
        handoff = {"handoff_schema": 3, "task": task(), "lease": {"record": result["record"]}}
        with (
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.validate_issue_body", return_value=task()),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.resolve_hesabgar_context", return_value=(manifest("active"), binding())),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command._validate_state_snapshot"),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command._validate_canonical_inbox"),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.build_issue_lease_request", return_value=request),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.execute_lease_operation", return_value=result) as execute,
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.build_schema3_handoff", return_value=handoff) as build_handoff,
        ):
            artifact = build_issue_lease_artifact(
                event(), central_root="/trusted/central", state_root="/trusted/state", token="test-token",
                base_sha=BASE, now=NOW, run_id=100, run_attempt=1,
            )
        self.assertEqual(artifact["status"], "verified")
        self.assertEqual(artifact["handoff"], handoff)
        self.assertTrue(artifact["lease_claimed"])
        self.assertEqual(execute.call_args.kwargs["owner"], "grok")
        self.assertEqual(execute.call_args.kwargs["base_sha"], BASE)
        self.assertEqual(build_handoff.call_args.kwargs["lease_result"], result)
        self.assertEqual(build_handoff.call_args.kwargs["provenance"], {
            "issue_number": 81,
            "issue_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/81",
            "issue_body_sha256": __import__("hashlib").sha256(
                event()["issue"]["body"].encode("utf-8")
            ).hexdigest(),
            "run_id": 100,
            "run_attempt": 1,
        })


    def _state_checkout(self, root: Path, record: dict, branch: str = "task-inbox") -> Path:
        root.mkdir()
        subprocess.run(["git", "init", "-b", branch, str(root)], check=True, capture_output=True)
        record_path = root / ".agent" / "inbox" / str(binding()["repository_id"]) / "81.json"
        record_path.parent.mkdir(parents=True)
        record_path.write_text(json.dumps(record), encoding="utf-8")
        return root

    def _canonical_record(self, **overrides):
        b = binding()
        t = task()
        artifact = {
            "implementation_eligible": True,
            "project_binding": b,
            "task": t,
        }
        record = {
            "repository_id": b["repository_id"],
            "repository": REPOSITORY_FULL_NAME,
            "issue_number": 81,
            "project_id": b["project_id"],
            "task_id": t["task_id"],
            "manifest_sha256": b["manifest_sha256"],
            "intake_artifact": artifact,
            "queue_status": "awaiting_claim",
            "session": None,
        }
        record.update(overrides)
        return record

    def test_canonical_inbox_fixture_accepts_exact_eligible_task(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._state_checkout(Path(tmp) / "state", self._canonical_record())
            record = _validate_canonical_inbox(
                root, task=task(), binding=binding(), issue_number=81,
            )
        self.assertEqual(record["queue_status"], "awaiting_claim")

    def test_canonical_inbox_fixture_rejects_non_eligible_task(self):
        record = self._canonical_record()
        record["intake_artifact"]["implementation_eligible"] = False
        with tempfile.TemporaryDirectory() as tmp:
            root = self._state_checkout(Path(tmp) / "state", record)
            with self.assertRaisesRegex(HesabgarIssueLeaseError, "not implementation-eligible"):
                _validate_canonical_inbox(root, task=task(), binding=binding(), issue_number=81)

    def test_canonical_inbox_fixture_rejects_cross_repository_record(self):
        record = self._canonical_record(repository_id=999)
        with tempfile.TemporaryDirectory() as tmp:
            root = self._state_checkout(Path(tmp) / "state", record)
            with self.assertRaisesRegex(HesabgarIssueLeaseError, "cross-project"):
                _validate_canonical_inbox(root, task=task(), binding=binding(), issue_number=81)

    def test_canonical_inbox_fixture_rejects_wrong_branch(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self._state_checkout(Path(tmp) / "state", self._canonical_record(), branch="main")
            with self.assertRaisesRegex(HesabgarIssueLeaseError, "must be on task-inbox"):
                _validate_canonical_inbox(root, task=task(), binding=binding(), issue_number=81)

    def test_registry_snapshot_fixture_accepts_identical_schema_and_manifest_digests(self):
        trusted = manifest("active")
        digest = manifest_digest(trusted)
        b = binding()
        b["manifest_sha256"] = digest
        with (
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.load_project_configuration",
                  side_effect=[(1, [trusted]), (1, [trusted])]),
        ):
            _validate_state_snapshot("/trusted/code", "/trusted/state", b)

    def test_registry_snapshot_fixture_rejects_schema_drift(self):
        trusted = manifest("active")
        b = binding()
        with (
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.load_project_configuration",
                  side_effect=[(1, [trusted]), (2, [trusted])]),
        ):
            with self.assertRaisesRegex(HesabgarIssueLeaseError, "snapshot is stale"):
                _validate_state_snapshot("/trusted/code", "/trusted/state", b)

    def test_active_claim_stops_before_transport_when_inbox_is_not_eligible(self):
        with (
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.validate_issue_body", return_value=task()),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.resolve_hesabgar_context", return_value=(manifest("active"), binding())),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command._validate_state_snapshot"),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command._validate_canonical_inbox",
                  side_effect=HesabgarIssueLeaseError("inbox is not eligible")),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.execute_lease_operation") as execute,
        ):
            with self.assertRaisesRegex(HesabgarIssueLeaseError, "not eligible"):
                build_issue_lease_artifact(
                    event(), central_root="/trusted/central", state_root="/trusted/state",
                    token="test-token", base_sha=BASE, now=NOW,
                )
        execute.assert_not_called()

    def test_active_claim_stops_before_inbox_or_transport_when_state_snapshot_is_stale(self):
        with (
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.validate_issue_body", return_value=task()),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.resolve_hesabgar_context", return_value=(manifest("active"), binding())),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command._validate_state_snapshot",
                  side_effect=HesabgarIssueLeaseError("registry snapshot is stale")),
            patch("tools.hesabgar_jet_ai.github_issue_lease_command._validate_canonical_inbox") as inbox,
            patch("tools.hesabgar_jet_ai.github_issue_lease_command.execute_lease_operation") as execute,
        ):
            with self.assertRaisesRegex(HesabgarIssueLeaseError, "stale"):
                build_issue_lease_artifact(
                    event(), central_root="/trusted/central", state_root="/trusted/state",
                    token="test-token", base_sha=BASE, now=NOW,
                )
        inbox.assert_not_called()
        execute.assert_not_called()

    def test_other_repository_is_rejected_before_registry_or_transport(self):
        payload = event()
        payload["repository"]["full_name"] = "someone/else"
        with self.assertRaises(HesabgarIssueLeaseError):
            build_issue_lease_artifact(payload, central_root="/trusted/central", state_root="/trusted/state",
                                       token="test-token", base_sha=BASE, now=NOW)

    def test_untrusted_comment_author_is_rejected(self):
        payload = event()
        payload["comment"]["author_association"] = "NONE"
        with self.assertRaises(HesabgarIssueLeaseError):
            build_issue_lease_artifact(payload, central_root="/trusted/central", state_root="/trusted/state",
                                       token="test-token", base_sha=BASE, now=NOW)

    def test_pull_request_comment_is_rejected(self):
        payload = event()
        payload["issue"]["pull_request"] = {"url": "https://api.github.com/pulls/1"}
        with self.assertRaises(HesabgarIssueLeaseError):
            build_issue_lease_artifact(payload, central_root="/trusted/central", state_root="/trusted/state",
                                       token="test-token", base_sha=BASE, now=NOW)

if __name__ == "__main__":
    unittest.main()
