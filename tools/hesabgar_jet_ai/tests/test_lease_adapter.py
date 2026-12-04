"""Fixture tests for the Hesabgar project-bound lease adapter."""
from __future__ import annotations

import copy
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tools.hesabgar_jet_ai.lease_adapter import (
    DEFAULT_BRANCH,
    MANIFEST_SHA256,
    MANIFEST_SCHEMA_VERSION,
    PROJECT_ID,
    REPOSITORY_FULL_NAME,
    REPOSITORY_ID,
    HesabgarLeaseAdapterError,
    authorize_lease_operation,
    execute_lease_operation,
    build_schema3_handoff,
    lease_namespace,
    resolve_hesabgar_context,
    validate_lease_binding,
)

BASE = "a" * 40
LOCK = "b" * 40
NOW = "2026-12-04T12:00:00Z"
CLAIMED = "2026-12-04T11:00:00Z"
EXPIRES = "2026-12-04T13:00:00Z"


def binding():
    return {
        "project_id": PROJECT_ID,
        "repository_id": REPOSITORY_ID,
        "repository_full_name": REPOSITORY_FULL_NAME,
        "default_branch": DEFAULT_BRANCH,
        "manifest_schema_version": MANIFEST_SCHEMA_VERSION,
        "manifest_sha256": MANIFEST_SHA256,
    }


def manifest(lifecycle="active"):
    return {
        "schema_version": MANIFEST_SCHEMA_VERSION,
        "project_id": PROJECT_ID,
        "repository": {
            "repository_id": REPOSITORY_ID,
            "full_name": REPOSITORY_FULL_NAME,
            "default_branch": DEFAULT_BRANCH,
        },
        "lifecycle": lifecycle,
        "operational_constraints": {
            "maximum_task_risk": "medium",
            "untrusted_code_execution": False,
            "paid_model_api": False,
        },
    }


def task():
    return {
        "schema_version": 2,
        "task_id": "hesabgar-test-task",
        "project_binding": binding(),
        "goal": "Fixture-only adapter contract test",
    }


def lease_result():
    record = {
        "schema_version": 2,
        "task_id": task()["task_id"],
        "owner": "chatgpt",
        "claim_id": "a" * 16,
        "status": "active",
        "claimed_at": CLAIMED,
        "expires_at": EXPIRES,
        "base_sha": BASE,
        "project_binding": binding(),
    }
    return {
        "task_id": record["task_id"],
        "owner": record["owner"],
        "claim_id": record["claim_id"],
        "status": record["status"],
        "base_sha": record["base_sha"],
        "expires_at": record["expires_at"],
        "record": record,
        "lock_branch": "agent-locks/projects/hesabgar-man/1423683236/hesabgar-test-task",
        "lock_commit": LOCK,
        "verified": True,
        "project_binding": binding(),
    }


class HesabgarBindingTests(unittest.TestCase):
    def test_trusted_central_binding_resolves_exact_hesabgar_manifest(self):
        trusted = manifest("registered")
        with (
            patch("tools.hesabgar_jet_ai.lease_adapter.load_project_configuration",
                  return_value=({"schema": 1}, [trusted])),
            patch("tools.hesabgar_jet_ai.lease_adapter.validate_task_project_binding",
                  return_value=binding()),
        ):
            resolved_manifest, resolved_binding = resolve_hesabgar_context(
                central_root="/trusted/central",
                task=task(),
                repository_metadata={
                "id": 1423683236,
                "full_name": REPOSITORY_FULL_NAME,
                "html_url": "https://github.com/" + REPOSITORY_FULL_NAME,
                "default_branch": DEFAULT_BRANCH,
            },
            )
        self.assertEqual(resolved_manifest, trusted)
        self.assertEqual(resolved_binding, binding())

    def test_repository_id_mismatch_is_rejected(self):
        with self.assertRaises(HesabgarLeaseAdapterError):
            resolve_hesabgar_context(
                central_root="/trusted/central",
                task=task(),
                repository_metadata={"id": 999, "full_name": REPOSITORY_FULL_NAME},
            )

    def test_real_pinned_central_manifest_resolves(self):
        central_root = os.environ.get("JET_AI_CENTRAL_ROOT")
        if not central_root:
            self.skipTest("Set JET_AI_CENTRAL_ROOT to run the central-registry integration fixture.")
        resolved_manifest, resolved_binding = resolve_hesabgar_context(
            central_root=central_root,
            task=task(),
            repository_metadata={
                "id": 1423683236,
                "full_name": REPOSITORY_FULL_NAME,
                "html_url": "https://github.com/" + REPOSITORY_FULL_NAME,
                "default_branch": DEFAULT_BRANCH,
            },
        )
        self.assertEqual(resolved_manifest["lifecycle"], "registered")
        self.assertEqual(resolved_binding, binding())

    def test_cross_project_binding_is_rejected(self):
        wrong = binding()
        wrong["project_id"] = "jet-vpn"
        with self.assertRaises(HesabgarLeaseAdapterError):
            validate_lease_binding(wrong)

    def test_stale_manifest_digest_is_rejected(self):
        wrong = binding()
        wrong["manifest_sha256"] = "0" * 64
        with self.assertRaises(HesabgarLeaseAdapterError):
            validate_lease_binding(wrong)

    def test_lease_namespace_is_project_and_repository_scoped(self):
        branch, path = lease_namespace(task_id=task()["task_id"], binding=binding())
        self.assertEqual(
            branch,
            "agent-locks/projects/hesabgar-man/1423683236/hesabgar-test-task",
        )
        self.assertEqual(
            path,
            ".agent-locks/projects/hesabgar-man/1423683236/hesabgar-test-task.json",
        )

    def test_registered_project_cannot_claim_or_renew_a_lease(self):
        with self.assertRaisesRegex(HesabgarLeaseAdapterError, "registered, not active"):
            authorize_lease_operation(
                manifest=manifest("registered"), binding=binding(), operation="claim"
            )

    def test_active_project_can_pass_the_lifecycle_gate(self):
        authorize_lease_operation(
            manifest=manifest("active"), binding=binding(), operation="claim"
        )

    def test_registered_project_is_blocked_before_shared_transport_is_called(self):
        from unittest.mock import patch
        with patch("jet_ai_control_plane.github_lease_git.claim_or_renew") as claim:
            with self.assertRaisesRegex(HesabgarLeaseAdapterError, "registered, not active"):
                execute_lease_operation(
                    manifest=manifest("registered"), binding=binding(),
                    operation="claim", task_id=task()["task_id"], owner="grok",
                    claim_id="a" * 16, token="test-token", now=NOW, base_sha=BASE,
                )
            claim.assert_not_called()

    def test_active_grok_claim_uses_shared_transport_and_exact_project_binding(self):
        from unittest.mock import patch
        result = lease_result()
        result["owner"] = "grok"
        result["record"]["owner"] = "grok"
        with patch(
            "jet_ai_control_plane.github_lease_git.claim_or_renew",
            return_value=result,
        ) as claim:
            actual = execute_lease_operation(
                manifest=manifest("active"), binding=binding(),
                operation="claim", task_id=task()["task_id"], owner="grok",
                claim_id="a" * 16, token="test-token", now=NOW, base_sha=BASE,
            )
        self.assertEqual(actual["record"]["owner"], "grok")
        self.assertEqual(actual["record"]["project_binding"], binding())
        self.assertEqual(claim.call_args.kwargs["repository"], REPOSITORY_FULL_NAME)
        self.assertEqual(claim.call_args.kwargs["project_binding"], binding())
        self.assertEqual(claim.call_args.kwargs["base_sha"], BASE)

    def test_adapter_claim_writes_project_scoped_record_to_local_bare_remote(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory(prefix="hesabgar-adapter-cas-") as tmp:
            root = Path(tmp)
            work = root / "work"
            bare = root / "remote.git"
            subprocess.run(["git", "init", "--bare", str(bare)], check=True,
                           capture_output=True, text=True)
            subprocess.run(["git", "init", str(work)], check=True,
                           capture_output=True, text=True)
            subprocess.run(["git", "config", "user.name", "Hesabgar Adapter Test"],
                           cwd=work, check=True, capture_output=True, text=True)
            subprocess.run(["git", "config", "user.email", "adapter-test@example.invalid"],
                           cwd=work, check=True, capture_output=True, text=True)
            subprocess.run(["git", "commit", "--allow-empty", "-m", "base"], cwd=work,
                           check=True, capture_output=True, text=True)
            base_sha = subprocess.run(
                ["git", "rev-parse", "HEAD"], cwd=work, check=True,
                capture_output=True, text=True,
            ).stdout.strip()
            subprocess.run(["git", "push", str(bare), "HEAD:refs/heads/main"], cwd=work,
                           check=True, capture_output=True, text=True)
            previous = Path.cwd()
            try:
                os.chdir(work)
                with patch(
                    "jet_ai_control_plane.github_lease_git._remote_url",
                    return_value=str(bare),
                ):
                    result = execute_lease_operation(
                        manifest=manifest("active"), binding=binding(),
                        operation="claim", task_id=task()["task_id"], owner="grok",
                        claim_id="c" * 16, token="test-token", now=NOW,
                        base_sha=base_sha,
                    )
                branch, path = lease_namespace(task_id=task()["task_id"], binding=binding())
                self.assertEqual(result["lock_branch"], branch)
                remote_ref = "refs/heads/" + branch
                remote_sha = subprocess.run(
                    ["git", "--git-dir", str(bare), "rev-parse", remote_ref],
                    check=True, capture_output=True, text=True,
                ).stdout.strip()
                self.assertEqual(remote_sha, result["lock_commit"])
                stored = json.loads(subprocess.run(
                    ["git", "--git-dir", str(bare), "show", remote_sha + ":" + path],
                    check=True, capture_output=True, text=True,
                ).stdout)
                self.assertEqual(stored["project_binding"], binding())
                self.assertEqual(stored["owner"], "grok")
                self.assertEqual(stored["base_sha"], base_sha)
                self.assertEqual(stored["claimed_at"], NOW)
            finally:
                os.chdir(previous)

    def test_renew_requires_previous_claim_before_transport(self):
        from unittest.mock import patch
        with patch("jet_ai_control_plane.github_lease_git.claim_or_renew") as claim:
            with self.assertRaisesRegex(HesabgarLeaseAdapterError, "previous active claim"):
                execute_lease_operation(
                    manifest=manifest("active"), binding=binding(),
                    operation="renew", task_id=task()["task_id"], owner="chatgpt",
                    claim_id="b" * 16, token="test-token", now=NOW,
                )
            claim.assert_not_called()

    def test_shared_transport_summary_base_mismatch_is_rejected(self):
        from unittest.mock import patch
        result = lease_result()
        result["base_sha"] = "c" * 40
        with patch(
            "jet_ai_control_plane.github_lease_git.claim_or_renew",
            return_value=result,
        ):
            with self.assertRaises(HesabgarLeaseAdapterError):
                execute_lease_operation(
                    manifest=manifest("active"), binding=binding(),
                    operation="claim", task_id=task()["task_id"], owner="chatgpt",
                    claim_id="a" * 16, token="test-token", now=NOW, base_sha=BASE,
                )

    def test_handoff_preserves_original_claimed_at_exactly(self):
        result = lease_result()
        handoff = build_schema3_handoff(
            task=task(), binding=binding(), operation="claim",
            lease_result=result, manifest=manifest("active"), now=NOW,
        )
        self.assertEqual(handoff["lease"]["record"]["claimed_at"], CLAIMED)
        self.assertEqual(handoff["lease"]["record"], result["record"])

    def test_schema3_handoff_includes_task_session_workflow_provenance(self):
        result = lease_result()
        handoff = build_schema3_handoff(
            task=task(), binding=binding(), operation="claim",
            lease_result=result, manifest=manifest("active"), now=NOW,
            provenance={
                "issue_number": 81,
                "issue_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/81",
                "issue_body_sha256": "c" * 64,
                "run_id": 12345,
                "run_attempt": 2,
            },
        )
        self.assertEqual(handoff["source"], "github-issue")
        self.assertEqual(handoff["handoff_id"], "issue-81-run-12345-attempt-2")
        self.assertEqual(handoff["issue"]["body_sha256"], "c" * 64)
        self.assertEqual(handoff["workflow"], {"run_id": 12345, "run_attempt": 2})

    def test_schema3_handoff_rejects_incomplete_workflow_provenance(self):
        result = lease_result()
        with self.assertRaises(HesabgarLeaseAdapterError):
            build_schema3_handoff(
                task=task(), binding=binding(), operation="claim",
                lease_result=result, manifest=manifest("active"), now=NOW,
                provenance={"issue_number": 81},
            )

    def test_missing_claimed_at_is_rejected(self):
        result = lease_result()
        del result["record"]["claimed_at"]
        with self.assertRaises(HesabgarLeaseAdapterError):
            build_schema3_handoff(
                task=task(), binding=binding(), operation="claim",
                lease_result=result, manifest=manifest("active"), now=NOW,
            )

    def test_cross_project_lease_record_is_rejected(self):
        result = lease_result()
        result["record"]["project_binding"]["project_id"] = "jet-vpn"
        result["project_binding"]["project_id"] = "jet-vpn"
        with self.assertRaises(HesabgarLeaseAdapterError):
            build_schema3_handoff(
                task=task(), binding=binding(), operation="claim",
                lease_result=result, manifest=manifest("active"), now=NOW,
            )

    def test_flattened_summary_mismatch_is_rejected(self):
        result = lease_result()
        result["base_sha"] = "c" * 40
        with self.assertRaises(HesabgarLeaseAdapterError):
            build_schema3_handoff(
                task=task(), binding=binding(), operation="claim",
                lease_result=result, manifest=manifest("active"), now=NOW,
            )

    def test_expired_lease_is_rejected(self):
        result = lease_result()
        result["record"]["expires_at"] = "2026-12-04T11:59:00Z"
        result["expires_at"] = "2026-12-04T11:59:00Z"
        with self.assertRaises(HesabgarLeaseAdapterError):
            build_schema3_handoff(
                task=task(), binding=binding(), operation="claim",
                lease_result=result, manifest=manifest("active"), now=NOW,
            )

    def test_task_project_binding_mismatch_is_rejected(self):
        changed = copy.deepcopy(task())
        changed["project_binding"]["repository_id"] = "1349356614"
        with self.assertRaises(HesabgarLeaseAdapterError):
            build_schema3_handoff(
                task=changed, binding=binding(), operation="claim",
                lease_result=lease_result(), manifest=manifest("active"), now=NOW,
            )


if __name__ == "__main__":
    unittest.main()
