"""Hesabgar session delivery tests; central session/persistence are mocked."""
from __future__ import annotations
import copy, hashlib, json, subprocess, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from jet_ai_control_plane.github_lease import lock_branch, make_lease
from jet_ai_control_plane.github_issue_intake import load_project_configuration
from jet_ai_control_plane.project_registry import manifest_digest
from tools.hesabgar_jet_ai.session_delivery import (
    HesabgarSessionDeliveryError, _create_recovery_bundle, derive_source_paths, prepare_and_persist_session,
)
from tools.hesabgar_jet_ai.tests.test_lease_adapter import (
    DEFAULT_BRANCH, MANIFEST_SCHEMA_VERSION, PROJECT_ID, REPOSITORY_FULL_NAME,
    REPOSITORY_ID, binding, manifest, task, BASE, NOW,
)

def git(root, *args):
    result = subprocess.run(["git", *args], cwd=root, text=True,
                            capture_output=True, check=False, shell=False)
    if result.returncode:
        raise AssertionError(result.stderr)
    return result.stdout.strip()

def event_payload(body="<!-- task -->"):
    return {
        "repository": {"id": int(REPOSITORY_ID), "full_name": REPOSITORY_FULL_NAME,
                       "html_url": "https://github.com/" + REPOSITORY_FULL_NAME,
                       "default_branch": DEFAULT_BRANCH},
        "issue": {"number": 81, "body": body,
                  "html_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/81"},
    }

def active_manifest():
    m = manifest("active")
    m["memory"] = {"required_documents": ["AGENTS.md"]}
    m["protected_paths"] = ["key.properties", ".github/workflows"]
    return m

class HesabgarSessionDeliveryTests(unittest.TestCase):
    def test_blocked_registered_artifact_does_not_touch_checkouts_or_session(self):
        with (
            patch("tools.hesabgar_jet_ai.session_delivery.prepare_human_task_session") as prepare,
            patch("tools.hesabgar_jet_ai.session_delivery.persist_task_session_state") as persist,
        ):
            result = prepare_and_persist_session(
                project_root="/does/not/exist/project", state_root="/does/not/exist/state",
                event={}, lease_artifact={"status": "blocked", "reason": "project_not_active",
                                           "project_lifecycle": "registered"},
                expected_run_id=100, expected_run_attempt=1, now=NOW,
            )
        self.assertEqual(result["status"], "blocked")
        self.assertFalse(result["workspace_prepared"])
        self.assertFalse(result["state_persisted"])
        prepare.assert_not_called()
        persist.assert_not_called()

    def test_unpushed_session_commit_is_preserved_as_verified_git_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            state = root / "state"
            state.mkdir()
            git(state, "init", "-b", "task-inbox")
            git(state, "config", "user.name", "Recovery Test")
            git(state, "config", "user.email", "recovery@example.invalid")
            (state / "README.md").write_text("base\\n", encoding="utf-8")
            git(state, "add", ".")
            git(state, "commit", "-m", "base")
            expected = git(state, "rev-parse", "HEAD")
            (state / "session.json").write_text("pending\\n", encoding="utf-8")
            git(state, "add", ".")
            git(state, "commit", "-m", "session state")
            bundle = root / "recovery.bundle"
            recovered = _create_recovery_bundle(state, expected, bundle)
            self.assertEqual(recovered, str(bundle))
            self.assertTrue(bundle.is_file())
            verify = subprocess.run(
                ["git", "bundle", "verify", str(bundle)], cwd=state,
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(verify.returncode, 0)

    def test_source_selection_uses_allow_exclude_and_protected_paths_at_pinned_revision(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            git(root, "init", "-b", "main")
            git(root, "config", "user.name", "Source Selector")
            git(root, "config", "user.email", "selector@example.invalid")
            files = {
                "AGENTS.md": "memory\n",
                "lib/main.dart": "void main() {}\n",
                "lib/secret.dart": "do not include\n",
                "key.properties": "secret\n",
                ".github/workflows/build.yml": "workflow\n",
                "docs/OTHER.md": "not allowed\n",
            }
            for name, value in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(value, encoding="utf-8")
            git(root, "add", ".")
            git(root, "commit", "-m", "source fixture")
            sha = git(root, "rev-parse", "HEAD")
            selected = derive_source_paths(
                project_root=root, source_revision=sha,
                task={"allow": ["lib/**", "key.properties", ".github/workflows/**"],
                      "exclude": ["lib/secret.dart"]},
                manifest=active_manifest(),
            )
        self.assertEqual(selected, ["lib/main.dart"])

    def test_verified_handoff_prepares_and_persists_exact_session_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            project = root / "project"
            state = root / "state"
            central_code = root / "central-code"
            project.mkdir()
            state.mkdir()
            central_code.mkdir()
            git(project, "init", "-b", "main")
            git(project, "config", "user.name", "Project Fixture")
            git(project, "config", "user.email", "project@example.invalid")
            (project / "AGENTS.md").write_text("# Memory\n", encoding="utf-8")
            (project / "lib").mkdir()
            (project / "lib/main.dart").write_text("void main() {}\n", encoding="utf-8")
            git(project, "add", ".")
            git(project, "commit", "-m", "base")
            base_sha = git(project, "rev-parse", "HEAD")

            git(state, "init", "-b", "task-inbox")
            git(state, "config", "user.name", "State Fixture")
            git(state, "config", "user.email", "state@example.invalid")
            inbox_path = state / ".agent/inbox" / REPOSITORY_ID / "81.json"
            inbox_path.parent.mkdir(parents=True)
            task_payload = task()
            task_payload["allow"] = ["lib/**"]
            task_payload["exclude"] = []
            task_payload["project_binding"] = binding()
            inbox = {
                "schema_version": 1, "queue_key": REPOSITORY_ID + ":81:" + task_payload["task_id"],
                "repository_id": REPOSITORY_ID, "repository": REPOSITORY_FULL_NAME,
                "issue_number": 81, "project_id": PROJECT_ID, "task_id": task_payload["task_id"],
                "manifest_sha256": binding()["manifest_sha256"], "queue_status": "awaiting_claim",
                "intake_artifact": {"implementation_eligible": True,
                                    "project_binding": binding(), "task": task_payload},
            }
            inbox_path.write_text(json.dumps(inbox, sort_keys=True), encoding="utf-8")
            git(state, "add", ".")
            git(state, "commit", "-m", "inbox baseline")
            expected_state_head = git(state, "rev-parse", "HEAD")

            body = "<!-- task -->"
            event = event_payload(body)
            manifest_value = active_manifest()
            lease = make_lease(
                task_id=task_payload["task_id"], owner="grok", claim_id="a" * 16,
                base_sha=base_sha, now=NOW, project_binding=binding(),
            )
            issue_url = event["issue"]["html_url"]
            body_sha = hashlib.sha256(body.encode("utf-8")).hexdigest()
            branch = lock_branch(task_payload["task_id"], binding())
            handoff = {
                "handoff_schema": 3,
                "handoff_id": "issue-81-run-100-attempt-1",
                "source": "github-issue",
                "repository": REPOSITORY_FULL_NAME,
                "project_binding": binding(),
                "issue": {"number": 81, "url": issue_url, "body_sha256": body_sha},
                "workflow": {"run_id": 100, "run_attempt": 1},
                "task": task_payload,
                "lease": {
                    "operation": "claim", "task_id": task_payload["task_id"],
                    "owner": lease["owner"], "claim_id": lease["claim_id"],
                    "status": lease["status"], "expires_at": lease["expires_at"],
                    "base_sha": lease["base_sha"], "lock_branch": branch,
                    "lock_commit": "b" * 40, "verified": True, "record": lease,
                },
            }
            lease_artifact = {
                "status": "verified", "operation": "claim", "task_id": task_payload["task_id"],
                "issue_number": 81, "result": {"base_sha": base_sha}, "handoff": handoff,
            }
            session_result = {
                "status": "human_session_prepared", "workspace": {"branch": "agent-task/test"},
                "context_sha256": "c" * 64, "handoff_ref": "handoff:sha256:" + "d" * 64,
                "audit_ref": "handoff:sha256:" + "e" * 64, "inbox_update": {"status": "session_updated"},
                "context": {"source_context": []},
            }
            persisted = {"status": "persisted", "commit_sha": "f" * 40, "pushed": True}
            with (
                patch("tools.hesabgar_jet_ai.session_delivery.load_project_configuration",
                      return_value=({"schema": 1}, [manifest_value])),
                patch("tools.hesabgar_jet_ai.session_delivery.manifest_digest",
                      return_value=binding()["manifest_sha256"]),
                patch("tools.hesabgar_jet_ai.session_delivery.prepare_human_task_session",
                      return_value=session_result) as prepare,
                patch("tools.hesabgar_jet_ai.session_delivery.persist_task_session_state",
                      return_value=persisted) as persist,
            ):
                result = prepare_and_persist_session(
                    project_root=project, state_root=state, central_code_root=central_code,
                    event=event, lease_artifact=lease_artifact, expected_run_id=100,
                    expected_run_attempt=1, now=NOW,
                )
            self.assertEqual(result["status"], "human_session_prepared")
            self.assertEqual(result["base_sha"], base_sha)
            self.assertEqual(result["persistence"], persisted)
            self.assertTrue(result["committed"])
            self.assertTrue(result["pushed"])
            self.assertEqual(prepare.call_args.kwargs["source_paths"], ["lib/main.dart"])
            self.assertEqual(prepare.call_args.kwargs["manifest"], manifest_value)
            self.assertEqual(persist.call_args.kwargs["expected_head"], expected_state_head)
            self.assertTrue(persist.call_args.kwargs["push"])

            stale_manifest = copy.deepcopy(manifest_value)
            stale_manifest["lifecycle"] = "registered"

            def digest_by_lifecycle(item):
                return binding()["manifest_sha256"] if item["lifecycle"] == "active" else "d" * 64

            with (
                patch(
                    "tools.hesabgar_jet_ai.session_delivery.load_project_configuration",
                    side_effect=[({"schema": 1}, [manifest_value]), ({"schema": 1}, [stale_manifest])],
                ),
                patch("tools.hesabgar_jet_ai.session_delivery.manifest_digest", side_effect=digest_by_lifecycle),
                patch("tools.hesabgar_jet_ai.session_delivery.prepare_human_task_session") as stale_prepare,
            ):
                with self.assertRaisesRegex(HesabgarSessionDeliveryError, "registry snapshot is stale"):
                    prepare_and_persist_session(
                        project_root=project, state_root=state, central_code_root=central_code,
                        event=event, lease_artifact=lease_artifact, expected_run_id=100,
                        expected_run_attempt=1, now=NOW,
                    )
                stale_prepare.assert_not_called()

    @unittest.skipUnless(os.environ.get("JET_AI_CENTRAL_ROOT"), "requires the pinned central fixture checkout")
    def test_active_handoff_runs_real_task_session_and_fast_forward_persistence(self):
        central_root = Path(os.environ["JET_AI_CENTRAL_ROOT"])
        schema, manifests = load_project_configuration(central_root)
        active = copy.deepcopy(next(x for x in manifests if x.get("project_id") == PROJECT_ID))
        active["lifecycle"] = "active"
        binding_value = {
            "project_id": PROJECT_ID,
            "repository_id": REPOSITORY_ID,
            "repository_full_name": REPOSITORY_FULL_NAME,
            "default_branch": DEFAULT_BRANCH,
            "manifest_schema_version": active["schema_version"],
            "manifest_sha256": manifest_digest(active),
        }
        task_value = {
            "schema_version": 2,
            "task_id": "session-delivery-live-fixture",
            "goal": "Exercise the complete data-only session delivery path.",
            "capability": "investigation",
            "risk": "low",
            "assigned_agent": "grok",
            "allow": ["lib/**"],
            "exclude": ["lib/generated/**"],
            "scope_reason": "A local-only integration fixture.",
            "verification_profiles": ["flutter-analysis"],
            "project_binding": binding_value,
        }
        body = json.dumps(task_value, sort_keys=True, separators=(",", ":"))
        metadata = {
            "id": int(REPOSITORY_ID), "full_name": REPOSITORY_FULL_NAME,
            "html_url": "https://github.com/" + REPOSITORY_FULL_NAME,
            "default_branch": DEFAULT_BRANCH,
        }
        with tempfile.TemporaryDirectory(prefix="hesabgar-full-session-") as tmp:
            root = Path(tmp)
            project = root / "project"
            project.mkdir()
            git(project, "init", "-b", "main")
            git(project, "config", "user.name", "Session Integration")
            git(project, "config", "user.email", "session@example.invalid")
            project_files = {
                "AGENTS.md": "# Agent rules\\n",
                "docs/PROJECT_CONTEXT.md": "# Project\\n",
                "docs/CURRENT_STATUS.md": "# Status\\n",
                "docs/NEXT_STEPS.md": "# Next\\n",
                "docs/DEVELOPMENT_LOG.md": "# Log\\n",
                "lib/main.dart": "void main() {}\\n",
            }
            for name, value in project_files.items():
                path = project / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(value, encoding="utf-8")
            git(project, "add", ".")
            git(project, "commit", "-m", "exact source baseline")
            base_sha = git(project, "rev-parse", "HEAD")

            bare = root / "central.git"
            state = root / "central-state"
            git(root, "init", "--bare", str(bare))
            state.mkdir()
            git(state, "init", "-b", "task-inbox")
            git(state, "config", "user.name", "Session Integration")
            git(state, "config", "user.email", "session@example.invalid")
            inbox_dir = state / ".agent/inbox" / REPOSITORY_ID
            inbox_dir.mkdir(parents=True)
            inbox_record = {
                "schema_version": 1,
                "queue_key": REPOSITORY_ID + ":81:" + task_value["task_id"],
                "repository_id": REPOSITORY_ID,
                "repository": REPOSITORY_FULL_NAME,
                "issue_number": 81,
                "project_id": PROJECT_ID,
                "task_id": task_value["task_id"],
                "manifest_sha256": binding_value["manifest_sha256"],
                "queue_status": "awaiting_claim",
                "intake_artifact": {
                    "implementation_eligible": True,
                    "project_binding": binding_value,
                    "task": task_value,
                },
            }
            (inbox_dir / "81.json").write_text(
                json.dumps(inbox_record, sort_keys=True, separators=(",", ":")),
                encoding="utf-8",
            )
            git(state, "add", ".")
            git(state, "commit", "-m", "canonical task inbox baseline")
            git(state, "remote", "add", "origin", str(bare))
            git(state, "push", "-u", "origin", "task-inbox")
            central_code = root / "central-code"
            central_code.mkdir()

            now = NOW
            lease = make_lease(
                task_id=task_value["task_id"], owner="grok", claim_id="f" * 16,
                base_sha=base_sha, now=now, project_binding=binding_value,
            )
            lock_ref = lock_branch(task_value["task_id"], binding_value)
            body_sha = hashlib.sha256(body.encode("utf-8")).hexdigest()
            handoff = {
                "handoff_schema": 3,
                "handoff_id": "issue-81-run-100-attempt-1",
                "source": "github-issue",
                "repository": REPOSITORY_FULL_NAME,
                "project_binding": binding_value,
                "issue": {
                    "number": 81,
                    "url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/81",
                    "body_sha256": body_sha,
                },
                "workflow": {"run_id": 100, "run_attempt": 1},
                "task": task_value,
                "lease": {
                    "operation": "claim",
                    "task_id": task_value["task_id"],
                    "owner": lease["owner"],
                    "claim_id": lease["claim_id"],
                    "status": lease["status"],
                    "expires_at": lease["expires_at"],
                    "base_sha": lease["base_sha"],
                    "lock_branch": lock_ref,
                    "lock_commit": "a" * 40,
                    "verified": True,
                    "record": lease,
                },
            }
            event = {
                "repository": metadata,
                "issue": {"number": 81, "body": body,
                          "html_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/81"},
            }
            artifact = {
                "status": "verified",
                "operation": "claim",
                "task_id": task_value["task_id"],
                "issue_number": 81,
                "result": {"base_sha": base_sha},
                "handoff": handoff,
            }
            with patch(
                "tools.hesabgar_jet_ai.session_delivery.load_project_configuration",
                return_value=(schema, [active]),
            ):
                result = prepare_and_persist_session(
                    project_root=project, state_root=state, central_code_root=central_code,
                    event=event, lease_artifact=artifact, expected_run_id=100,
                    expected_run_attempt=1, now=now,
                )
            self.assertEqual(result["status"], "human_session_prepared")
            self.assertTrue(result["committed"])
            self.assertTrue(result["pushed"])
            self.assertTrue(result["persistence"]["pushed"])
            self.assertEqual(result["base_sha"], base_sha)
            self.assertTrue(result["context_sha256"])
            self.assertEqual(git(state, "rev-parse", "HEAD"), result["persistence"]["commit_sha"])
            remote_head = subprocess.run(
                ["git", "--git-dir", str(bare), "rev-parse", "refs/heads/task-inbox"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            self.assertEqual(remote_head, result["persistence"]["commit_sha"])
            persisted_record = json.loads(
                (state / ".agent/inbox" / REPOSITORY_ID / "81.json").read_text(encoding="utf-8")
            )
            self.assertEqual(persisted_record["queue_status"], "in_progress")
            self.assertEqual(persisted_record["session"]["latest_handoff_ref"], result["handoff_ref"])
            self.assertEqual(persisted_record["session"]["latest_audit_ref"], result["audit_ref"])

    def test_invalid_schema3_handoff_is_rejected_before_session(self):
        with self.assertRaises(HesabgarSessionDeliveryError):
            prepare_and_persist_session(
                project_root="/not-used", state_root="/not-used",
                event={}, lease_artifact={"status": "verified", "handoff": {}},
                expected_run_id=101, expected_run_attempt=1, now=NOW,
            )

if __name__ == "__main__":
    unittest.main()
