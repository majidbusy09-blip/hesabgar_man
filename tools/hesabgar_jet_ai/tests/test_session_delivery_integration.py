"""Local-only integration tests for the real Hesabgar and central session path.

These tests use temporary project/state repositories and a local bare remote.
They call the real session-delivery, central task-session, and persistence
functions. No GitHub API, real lease transport, model, or project code runs.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from jet_ai_control_plane.github_issue_intake import load_project_configuration
from jet_ai_control_plane.github_lease import lock_branch, make_lease
from jet_ai_control_plane.project_registry import manifest_digest
from jet_ai_control_plane.session_state_persistence import persist_task_session_state
from tools.hesabgar_jet_ai.session_delivery import prepare_and_persist_session

REPOSITORY_ID = "1423683236"
REPOSITORY_FULL_NAME = "majidbusy09-blip/hesabgar_man"
PROJECT_ID = "hesabgar-man"
ISSUE_NUMBER = 81
RUN_ID = 1234567
RUN_ATTEMPT = 1
NOW = "2026-12-05T00:00:00Z"
LOCK_COMMIT = "b" * 40


def git(root: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *args], cwd=root, text=True, encoding="utf-8",
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, shell=False,
    )
    if result.returncode:
        raise AssertionError("git " + " ".join(args) + " failed: " + result.stderr)
    return result.stdout.strip()


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf-8")


def copy_active_central_config(source: Path, target: Path) -> tuple[dict, list[dict], dict, dict]:
    """Copy only declarative central schema/manifests and activate a synthetic fixture."""
    target.mkdir(parents=True, exist_ok=True)
    shutil.copytree(source / "schemas", target / "schemas")
    shutil.copytree(source / "projects", target / "projects")
    manifest_path = target / "projects" / PROJECT_ID / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    manifest["lifecycle"] = "active"
    write_json(manifest_path, manifest)
    schema, manifests = load_project_configuration(target)
    selected = [item for item in manifests if item.get("project_id") == PROJECT_ID]
    if len(selected) != 1:
        raise AssertionError("Synthetic central configuration must contain one Hesabgar manifest.")
    active = selected[0]
    repository = active["repository"]
    binding = {
        "project_id": active["project_id"],
        "repository_id": repository["repository_id"],
        "repository_full_name": repository["full_name"],
        "default_branch": repository["default_branch"],
        "manifest_schema_version": active["schema_version"],
        "manifest_sha256": manifest_digest(active),
    }
    return schema, manifests, active, binding


def make_task(binding: dict) -> dict:
    return {
        "schema_version": 2,
        "task_id": "hesabgar-local-integration",
        "goal": "Exercise the real local session delivery path without external services.",
        "capability": "implementation",
        "risk": "low",
        "assigned_agent": "grok",
        "allow": ["lib/**"],
        "exclude": [],
        "scope_reason": "Synthetic integration fixture limited to one tracked Dart source file.",
        "verification_profiles": ["flutter-tests"],
        "project_binding": binding,
    }


def create_fixture(root: Path) -> dict:
    central_source_value = os.environ.get("JET_AI_CENTRAL_ROOT")
    if not central_source_value:
        raise AssertionError("JET_AI_CENTRAL_ROOT must point to the pinned central checkout.")
    central_source = Path(central_source_value).resolve(strict=True)

    project = root / "project"
    state = root / "state"
    central_code = root / "central-code"
    bare = root / "task-inbox.git"
    racer = root / "racer"
    project.mkdir()
    state.mkdir()

    schema, manifests, manifest, binding = copy_active_central_config(central_source, central_code)
    copy_active_central_config(central_source, state)

    # Build a clean synthetic project checkout with every required memory file.
    required_docs = manifest["memory"]["required_documents"]
    for relative in required_docs:
        target = project / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("# Fixture memory\n", encoding="utf-8")
    (project / "lib").mkdir(parents=True, exist_ok=True)
    (project / "lib" / "main.dart").write_text("void main() {}\n", encoding="utf-8")
    git(project, "init", "-b", "main")
    git(project, "config", "user.name", "JET AI Integration Fixture")
    git(project, "config", "user.email", "integration@example.invalid")
    git(project, "add", ".")
    git(project, "commit", "-m", "synthetic Hesabgar project base")
    base_sha = git(project, "rev-parse", "HEAD")

    task = make_task(binding)
    inbox = {
        "schema_version": 1,
        "queue_key": REPOSITORY_ID + ":" + str(ISSUE_NUMBER) + ":" + task["task_id"],
        "repository_id": REPOSITORY_ID,
        "repository": REPOSITORY_FULL_NAME,
        "issue_number": ISSUE_NUMBER,
        "project_id": PROJECT_ID,
        "task_id": task["task_id"],
        "manifest_sha256": binding["manifest_sha256"],
        "queue_status": "awaiting_claim",
        "intake_artifact": {
            "implementation_eligible": True,
            "project_binding": binding,
            "task": task,
        },
    }
    write_json(state / ".agent" / "inbox" / REPOSITORY_ID / (str(ISSUE_NUMBER) + ".json"), inbox)

    git(state, "init", "-b", "task-inbox")
    git(state, "config", "user.name", "JET AI State Fixture")
    git(state, "config", "user.email", "state@example.invalid")
    git(state, "add", ".")
    git(state, "commit", "-m", "synthetic central inbox baseline")
    expected_state_head = git(state, "rev-parse", "HEAD")

    bare.mkdir()
    git(root, "init", "--bare", str(bare))
    git(state, "remote", "add", "origin", str(bare))
    git(state, "push", "-u", "origin", "task-inbox")
    git(bare, "symbolic-ref", "HEAD", "refs/heads/task-inbox")

    body = "<!-- synthetic task issue -->"
    event = {
        "repository": {
            "id": int(REPOSITORY_ID),
            "full_name": REPOSITORY_FULL_NAME,
            "html_url": "https://github.com/" + REPOSITORY_FULL_NAME,
            "default_branch": "main",
        },
        "issue": {
            "number": ISSUE_NUMBER,
            "body": body,
            "html_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/" + str(ISSUE_NUMBER),
        },
    }
    lease_record = make_lease(
        task_id=task["task_id"],
        owner="grok",
        claim_id="a" * 16,
        base_sha=base_sha,
        now=NOW,
        project_binding=binding,
    )
    branch = lock_branch(task["task_id"], binding)
    handoff = {
        "handoff_schema": 3,
        "handoff_id": "issue-" + str(ISSUE_NUMBER) + "-run-" + str(RUN_ID) + "-attempt-" + str(RUN_ATTEMPT),
        "source": "github-issue",
        "repository": REPOSITORY_FULL_NAME,
        "project_binding": binding,
        "issue": {
            "number": ISSUE_NUMBER,
            "url": event["issue"]["html_url"],
            "body_sha256": hashlib.sha256(body.encode("utf-8")).hexdigest(),
        },
        "workflow": {"run_id": RUN_ID, "run_attempt": RUN_ATTEMPT},
        "task": task,
        "lease": {
            "operation": "claim",
            "task_id": task["task_id"],
            "owner": lease_record["owner"],
            "claim_id": lease_record["claim_id"],
            "status": lease_record["status"],
            "expires_at": lease_record["expires_at"],
            "base_sha": lease_record["base_sha"],
            "lock_branch": branch,
            "lock_commit": LOCK_COMMIT,
            "verified": True,
            "record": lease_record,
        },
    }
    lease_artifact = {
        "status": "verified",
        "operation": "claim",
        "task_id": task["task_id"],
        "issue_number": ISSUE_NUMBER,
        "result": {"base_sha": base_sha},
        "handoff": handoff,
    }
    return {
        "project": project,
        "state": state,
        "central_code": central_code,
        "bare": bare,
        "racer": racer,
        "base_sha": base_sha,
        "expected_state_head": expected_state_head,
        "binding": binding,
        "task": task,
        "event": event,
        "lease_artifact": lease_artifact,
    }


class RealSessionDeliveryIntegrationTests(unittest.TestCase):
    def test_real_task_session_and_persistence_push_canonical_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fixture = create_fixture(root)
            central_src = str(fixture["central_code"] / "src")
            if central_src not in sys.path:
                sys.path.insert(0, central_src)
            from jet_ai_control_plane.audit_store import ProjectAuditStore
            result = prepare_and_persist_session(
                project_root=fixture["project"],
                state_root=fixture["state"],
                central_code_root=fixture["central_code"],
                event=fixture["event"],
                lease_artifact=fixture["lease_artifact"],
                expected_run_id=RUN_ID,
                expected_run_attempt=RUN_ATTEMPT,
                now=NOW,
            )

            self.assertEqual(result["status"], "human_session_prepared")
            self.assertEqual(result["base_sha"], fixture["base_sha"])
            self.assertTrue(result["pushed"])
            self.assertFalse(result["code_executed"])
            self.assertFalse(result["patch_applied"])
            self.assertEqual(result["persistence"]["status"], "persisted")
            self.assertEqual(result["persistence"]["expected_parent"], fixture["expected_state_head"])
            self.assertFalse(result["persistence"]["force_push"])
            self.assertFalse(result["persistence"]["rebase_attempted"])

            commit = result["persistence"]["commit_sha"]
            remote_head = git(fixture["bare"], "rev-parse", "refs/heads/task-inbox")
            self.assertEqual(remote_head, commit)
            self.assertEqual(git(fixture["state"], "rev-parse", "HEAD^"), fixture["expected_state_head"])
            self.assertEqual(git(fixture["project"], "rev-parse", "HEAD"), fixture["base_sha"])
            self.assertEqual(git(fixture["project"], "branch", "--show-current"), result["workspace"]["branch"])

            raw_inbox = git(
                fixture["bare"], "show",
                commit + ":.agent/inbox/" + REPOSITORY_ID + "/" + str(ISSUE_NUMBER) + ".json",
            )
            persisted_inbox = json.loads(raw_inbox)
            self.assertEqual(persisted_inbox["queue_status"], "in_progress")
            self.assertEqual(persisted_inbox["session"]["status"], "workspace_prepared")
            self.assertEqual(persisted_inbox["session"]["latest_handoff_ref"], result["handoff_ref"])
            self.assertEqual(persisted_inbox["session"]["latest_audit_ref"], result["audit_ref"])

            tracked = set(git(fixture["bare"], "ls-tree", "-r", "--name-only", commit).splitlines())
            namespace = (
                "docs/generated/projects/" + PROJECT_ID + "/" + REPOSITORY_ID + "/"
                + fixture["binding"]["manifest_sha256"] + "/" + fixture["base_sha"]
                + "/handoffs/" + fixture["task"]["task_id"] + "/"
            )
            handoff_digest = result["handoff_ref"].removeprefix("handoff:sha256:")
            audit_digest = result["audit_ref"].removeprefix("handoff:sha256:")
            self.assertIn(namespace + handoff_digest + ".json", tracked)
            self.assertIn(namespace + audit_digest + ".json", tracked)
            handoff_record = json.loads(git(
                fixture["bare"], "show", commit + ":" + namespace + handoff_digest + ".json",
            ))
            audit_record = json.loads(git(
                fixture["bare"], "show", commit + ":" + namespace + audit_digest + ".json",
            ))
            self.assertEqual(handoff_record["record_type"], "task_handoff")
            self.assertEqual(handoff_record["payload"]["latest_audit_ref"], result["audit_ref"])
            self.assertEqual(audit_record["record_type"], "audit_event")
            self.assertEqual(audit_record["payload"]["event"]["event_type"], "workspace_prepared")
            self.assertEqual(audit_record["payload"]["event"]["source_sha"], fixture["base_sha"])
            audit_store = ProjectAuditStore(
                fixture["state"],
                project_binding=fixture["binding"],
                task_id=fixture["task"]["task_id"],
                source_revision=fixture["base_sha"],
            )
            audit_events = audit_store.load_chain(result["audit_ref"])
            self.assertEqual(
                [event["event_type"] for event in audit_events],
                ["task_intake", "lease_claimed", "context_built", "workspace_prepared"],
            )
            self.assertEqual(audit_events[-1]["sequence"], 4)

    def test_real_persistence_refuses_remote_race_and_preserves_recovery_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fixture = create_fixture(root)
            recovery_bundle = root / "recovery" / "session-state.bundle"
            real_persist = persist_task_session_state

            def advance_remote_then_persist(**kwargs):
                # Simulate another writer advancing task-inbox after this runner's checkout.
                git(root, "clone", "--branch", "task-inbox", str(fixture["bare"]), str(fixture["racer"]))
                git(fixture["racer"], "config", "user.name", "Concurrent Writer")
                git(fixture["racer"], "config", "user.email", "racer@example.invalid")
                (fixture["racer"] / "concurrent.txt").write_text("remote advance\n", encoding="utf-8")
                git(fixture["racer"], "add", "concurrent.txt")
                git(fixture["racer"], "commit", "-m", "concurrent task-inbox update")
                git(fixture["racer"], "push", "origin", "task-inbox")
                return real_persist(**kwargs)

            with patch(
                "tools.hesabgar_jet_ai.session_delivery.persist_task_session_state",
                side_effect=advance_remote_then_persist,
            ):
                result = prepare_and_persist_session(
                    project_root=fixture["project"],
                    state_root=fixture["state"],
                    central_code_root=fixture["central_code"],
                    event=fixture["event"],
                    lease_artifact=fixture["lease_artifact"],
                    expected_run_id=RUN_ID,
                    expected_run_attempt=RUN_ATTEMPT,
                    now=NOW,
                    recovery_bundle_path=recovery_bundle,
                )

            self.assertEqual(result["status"], "persistence_failed")
            self.assertFalse(result["code_executed"])
            self.assertFalse(result["patch_applied"])
            self.assertTrue(recovery_bundle.is_file())
            verify = subprocess.run(
                ["git", "bundle", "verify", str(recovery_bundle)],
                cwd=fixture["state"], text=True, capture_output=True, check=False, shell=False,
            )
            self.assertEqual(verify.returncode, 0, verify.stderr)
            local_commit = result["local_state_commit"]
            self.assertEqual(git(fixture["state"], "rev-parse", "HEAD"), local_commit)
            self.assertEqual(git(fixture["state"], "rev-parse", "HEAD^"), fixture["expected_state_head"])
            remote_head = git(fixture["bare"], "rev-parse", "refs/heads/task-inbox")
            self.assertEqual(remote_head, git(fixture["racer"], "rev-parse", "HEAD"))
            self.assertNotEqual(remote_head, local_commit)


if __name__ == "__main__":
    unittest.main()
