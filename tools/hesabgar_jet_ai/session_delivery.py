"""Prepare and persist a human-operated Hesabgar task session.

This module is data-only: it builds bounded context from the exact leased base
revision, prepares a clean local task branch, writes immutable handoff/audit
records to the separate task-inbox checkout, and pushes only the validated
session-state delta using the central fast-forward-only persistence contract.
It never invokes a model, executes application code, applies patches, or merges.
"""
from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import os
import re
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from jet_ai_control_plane.github_issue_intake import load_project_configuration
from jet_ai_control_plane.handoff_contract import validate_schema3_handoff
from jet_ai_control_plane.project_namespace import validate_project_binding
from jet_ai_control_plane.project_registry import manifest_digest
from jet_ai_control_plane.session_state_persistence import (
    SessionPersistenceError,
    persist_task_session_state,
)
from jet_ai_control_plane.task_session import (
    TaskSessionError,
    prepare_human_task_session,
)

from .lease_adapter import (
    HesabgarLeaseAdapterError,
    PROJECT_ID,
    REPOSITORY_FULL_NAME,
    REPOSITORY_ID,
)

SHA_RE = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
PROTECTED_PARTS = {
    ".git", ".agent", ".secrets", "secrets", "credentials",
    "keystore", "signing", "release-assets",
}
PROTECTED_NAMES = {
    ".env", ".env.local", ".env.production", "key.properties",
    "credentials.json", "google-services.json", "upload-keystore.jks",
}
PROTECTED_SUFFIXES = {".pem", ".p12", ".pfx", ".jks", ".keystore", ".mobileprovision"}


class HesabgarSessionDeliveryError(ValueError):
    """The verified lease could not be safely converted into a durable session."""


def _git(root: Path, *args: str, check: bool = True) -> str:
    result = subprocess.run(
        ["git", *args], cwd=root, text=True, encoding="utf-8",
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, shell=False,
    )
    if check and result.returncode:
        raise HesabgarSessionDeliveryError("Fixed Git operation failed: " + result.stderr.strip()[:800])
    return result.stdout.strip()


def _real_git_root(value: str | Path, label: str) -> Path:
    path = Path(value)
    if path.is_symlink() or not path.is_dir() or not (path / ".git").exists():
        raise HesabgarSessionDeliveryError(label + " must be a real Git working tree.")
    return path.resolve(strict=True)


def derive_source_paths(
    *, project_root: Path, source_revision: str, task: dict[str, Any],
    manifest: dict[str, Any], max_total_files: int = 100,
) -> list[str]:
    """Select tracked files deterministically from task allow/exclude patterns."""
    if not SHA_RE.fullmatch(source_revision or ""):
        raise HesabgarSessionDeliveryError("Source revision must be a full Git SHA.")
    allowed = task.get("allow")
    excluded = task.get("exclude")
    memory = manifest.get("memory")
    required = memory.get("required_documents") if isinstance(memory, dict) else None
    protected = manifest.get("protected_paths", [])
    if not isinstance(allowed, list) or not allowed or not isinstance(excluded, list):
        raise HesabgarSessionDeliveryError("Task allow/exclude patterns are incomplete.")
    if not isinstance(required, list) or not isinstance(protected, list):
        raise HesabgarSessionDeliveryError("Trusted manifest memory/protected path policy is malformed.")
    result = subprocess.run(
        ["git", "ls-tree", "-r", "-z", "--name-only", source_revision],
        cwd=project_root, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, shell=False,
    )
    if result.returncode:
        raise HesabgarSessionDeliveryError("Could not enumerate tracked files at the pinned source revision.")
    try:
        paths = [item.decode("utf-8", errors="strict") for item in result.stdout.split(b"\0") if item]
    except UnicodeDecodeError as exc:
        raise HesabgarSessionDeliveryError("Tracked source paths are not valid UTF-8.") from exc
    selected = []
    required_set = set(required)
    for path in sorted(paths):
        parts = path.split("/")
        name = parts[-1].lower()
        if path in required_set:
            continue
        if any(part.lower() in PROTECTED_PARTS for part in parts):
            continue
        if name in PROTECTED_NAMES or name.startswith(".env") or Path(name).suffix in PROTECTED_SUFFIXES:
            continue
        if any(path == item or path.startswith(item.rstrip("/") + "/") for item in protected if isinstance(item, str)):
            continue
        if any(fnmatch.fnmatchcase(path, pattern) for pattern in excluded):
            continue
        if any(fnmatch.fnmatchcase(path, pattern) for pattern in allowed):
            selected.append(path)
    limit = max_total_files - len(required_set)
    if limit < 1 or not selected:
        raise HesabgarSessionDeliveryError("No eligible source files remain inside the task allowlist.")
    if len(selected) > limit:
        raise HesabgarSessionDeliveryError(
            "Task allowlist selects too many source files; narrow the allowlist before session preparation."
        )
    return selected


def _read_inbox_session(state_root: Path, *, binding: dict[str, Any], issue_number: int, task_id: str):
    path = state_root / ".agent" / "inbox" / REPOSITORY_ID / (str(issue_number) + ".json")
    if path.is_symlink() or not path.is_file():
        raise HesabgarSessionDeliveryError("Canonical central inbox record is missing or unsafe.")
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise HesabgarSessionDeliveryError("Canonical central inbox record is unreadable.") from exc
    if (
        not isinstance(record, dict)
        or record.get("repository_id") != REPOSITORY_ID
        or record.get("repository") != REPOSITORY_FULL_NAME
        or record.get("issue_number") != issue_number
        or record.get("task_id") != task_id
        or record.get("project_id") != PROJECT_ID
        or record.get("manifest_sha256") != binding.get("manifest_sha256")
    ):
        raise HesabgarSessionDeliveryError("Central inbox identity differs from the exact Hesabgar task.")
    artifact = record.get("intake_artifact")
    if (
        not isinstance(artifact, dict)
        or artifact.get("implementation_eligible") is not True
        or artifact.get("project_binding") != binding
        or not isinstance(artifact.get("task"), dict)
        or artifact["task"].get("task_id") != task_id
    ):
        raise HesabgarSessionDeliveryError("Central inbox task is not implementation-eligible.")
    status = record.get("queue_status")
    session = record.get("session")
    if status == "awaiting_claim":
        if session is not None:
            raise HesabgarSessionDeliveryError("Awaiting-claim inbox record unexpectedly contains a session.")
        return None, None
    if status == "in_progress" and isinstance(session, dict) and session.get("status") == "workspace_prepared":
        handoff_ref = session.get("latest_handoff_ref")
        audit_ref = session.get("latest_audit_ref")
        if not isinstance(handoff_ref, str) or not isinstance(audit_ref, str):
            raise HesabgarSessionDeliveryError("Existing session references are incomplete.")
        return handoff_ref, audit_ref
    raise HesabgarSessionDeliveryError("Inbox task is not in an eligible claim or resume state.")


def _create_recovery_bundle(state_root: Path, expected_head: str, bundle_path: str | Path) -> str | None:
    """Preserve a local state commit if a fast-forward push was refused."""
    local_head = _git(state_root, "rev-parse", "HEAD")
    if local_head == expected_head:
        return None
    if not SHA_RE.fullmatch(expected_head) or not SHA_RE.fullmatch(local_head):
        raise HesabgarSessionDeliveryError("Cannot bundle an unverified local state commit.")
    target = Path(bundle_path)
    target.parent.mkdir(parents=True, exist_ok=True)
    created = subprocess.run(
        ["git", "bundle", "create", str(target), "HEAD", "^" + expected_head],
        cwd=state_root, text=True, capture_output=True, check=False, shell=False,
    )
    if created.returncode:
        raise HesabgarSessionDeliveryError("Could not preserve the unpushed central state commit as a recovery bundle.")
    verified = subprocess.run(
        ["git", "bundle", "verify", str(target)],
        cwd=state_root, text=True, capture_output=True, check=False, shell=False,
    )
    if verified.returncode:
        raise HesabgarSessionDeliveryError("The central state recovery bundle failed verification.")
    return str(target)


def prepare_and_persist_session(
    *,
    project_root: str | Path,
    state_root: str | Path,
    central_code_root: str | Path | None = None,
    event: dict[str, Any],
    lease_artifact: dict[str, Any],
    expected_run_id: int,
    expected_run_attempt: int,
    now: str,
    recovery_bundle_path: str | Path | None = None,
) -> dict[str, Any]:
    if lease_artifact.get("status") == "blocked":
        return {
            "status": "blocked",
            "reason": lease_artifact.get("reason", "lease_not_verified"),
            "project_lifecycle": lease_artifact.get("project_lifecycle"),
            "workspace_prepared": False,
            "state_persisted": False,
            "code_executed": False,
            "patch_applied": False,
        }
    if lease_artifact.get("status") != "verified" or not isinstance(lease_artifact.get("handoff"), dict):
        raise HesabgarSessionDeliveryError("A verified claim/renew schema-3 handoff artifact is required.")
    project = _real_git_root(project_root, "Hesabgar project checkout")
    state = _real_git_root(state_root, "Central task-inbox checkout")
    if project == state or project in state.parents or state in project.parents:
        raise HesabgarSessionDeliveryError("Project and control-plane state checkouts must be separate sibling trees.")
    if _git(state, "branch", "--show-current") != "task-inbox":
        raise HesabgarSessionDeliveryError("Central state checkout must be on task-inbox.")
    expected_state_head = _git(state, "rev-parse", "HEAD")
    if not SHA_RE.fullmatch(expected_state_head):
        raise HesabgarSessionDeliveryError("Central task-inbox head is malformed.")

    handoff = lease_artifact["handoff"]
    try:
        validated = validate_schema3_handoff(handoff, repository_full_name=REPOSITORY_FULL_NAME)
        binding = validate_project_binding(validated["project_binding"])
    except Exception as exc:
        raise HesabgarSessionDeliveryError("Schema-3 handoff failed the shared central contract.") from exc
    task = validated["task"]
    lease_record = validated["lease_record"]
    issue = handoff.get("issue")
    workflow = handoff.get("workflow")
    if (
        handoff.get("source") != "github-issue"
        or not isinstance(issue, dict)
        or not isinstance(workflow, dict)
        or isinstance(issue.get("number"), bool)
        or not isinstance(issue.get("number"), int)
        or isinstance(workflow.get("run_id"), bool)
        or workflow.get("run_id") != expected_run_id
        or isinstance(workflow.get("run_attempt"), bool)
        or workflow.get("run_attempt") != expected_run_attempt
        or handoff.get("handoff_id") != (
            "issue-" + str(issue.get("number")) + "-run-" + str(expected_run_id)
            + "-attempt-" + str(expected_run_attempt)
        )
    ):
        raise HesabgarSessionDeliveryError("Handoff Issue/workflow provenance does not match this workflow run.")
    if (
        binding.get("project_id") != PROJECT_ID
        or binding.get("repository_id") != REPOSITORY_ID
        or binding.get("repository_full_name") != REPOSITORY_FULL_NAME
        or task.get("task_id") != lease_artifact.get("task_id")
        or issue.get("number") != lease_artifact.get("issue_number")
        or lease_record.get("base_sha") != lease_artifact.get("result", {}).get("base_sha")
    ):
        raise HesabgarSessionDeliveryError("Handoff does not match the fixed Hesabgar task and lease identity.")
    repo_metadata = event.get("repository") if isinstance(event, dict) else None
    if not isinstance(repo_metadata, dict) or repo_metadata.get("full_name") != REPOSITORY_FULL_NAME:
        raise HesabgarSessionDeliveryError("Workflow event has no trusted Hesabgar repository metadata.")

    schema, manifests = load_project_configuration(state)
    if central_code_root is None:
        raise HesabgarSessionDeliveryError("Pinned central code checkout is required for state freshness validation.")
    code_root = Path(central_code_root)
    if code_root.is_symlink() or not code_root.is_dir():
        raise HesabgarSessionDeliveryError("Pinned central code checkout is missing or unsafe.")
    code_schema, code_manifests = load_project_configuration(code_root)
    state_digests = {
        item.get("project_id"): manifest_digest(item) for item in manifests
    }
    code_digests = {
        item.get("project_id"): manifest_digest(item) for item in code_manifests
    }
    if schema != code_schema or state_digests != code_digests:
        raise HesabgarSessionDeliveryError(
            "Central task-inbox registry snapshot is stale relative to the pinned central code checkout."
        )
    matches = [item for item in manifests if item.get("project_id") == PROJECT_ID]
    if len(matches) != 1:
        raise HesabgarSessionDeliveryError("Central state checkout must contain one Hesabgar manifest.")
    manifest = matches[0]
    if (
        manifest.get("lifecycle") != "active"
        or manifest_digest(manifest) != binding.get("manifest_sha256")
        or lease_artifact.get("operation") not in {"claim", "renew"}
    ):
        raise HesabgarSessionDeliveryError("Central manifest is not active or no longer matches the handoff.")

    issue_body = event.get("issue", {}).get("body", "")
    if not isinstance(issue_body, str):
        raise HesabgarSessionDeliveryError("GitHub Issue body is unavailable.")
    body_digest = hashlib.sha256(issue_body.encode("utf-8")).hexdigest()
    if (
        issue.get("body_sha256") != body_digest
        or issue.get("url") != "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/" + str(issue["number"])
        or issue["number"] != event.get("issue", {}).get("number")
    ):
        raise HesabgarSessionDeliveryError("Handoff Issue fingerprint does not match the live event.")

    # A new claim is pinned to the checked-out base. A renewal may refer to an
    # older base; switch only a clean ephemeral checkout to that exact commit.
    if _git(project, "status", "--porcelain", "--untracked-files=all"):
        raise HesabgarSessionDeliveryError("Project checkout is dirty; refusing exact-base workspace preparation.")
    base_sha = lease_record["base_sha"]
    _git(project, "cat-file", "-e", base_sha + "^{commit}")
    if _git(project, "rev-parse", "HEAD") != base_sha:
        _git(project, "checkout", "--detach", base_sha)
    if _git(project, "rev-parse", "HEAD") != base_sha:
        raise HesabgarSessionDeliveryError("Project checkout did not reach the exact lease base SHA.")

    previous_handoff_ref, previous_audit_ref = _read_inbox_session(
        state, binding=binding, issue_number=issue["number"], task_id=task["task_id"],
    )
    source_paths = derive_source_paths(
        project_root=project, source_revision=base_sha, task=task, manifest=manifest,
    )
    session = prepare_human_task_session(
        project_root=project,
        state_root=state,
        manifest=manifest,
        schema=schema,
        existing_manifests=[item for item in manifests if item.get("project_id") != PROJECT_ID],
        handoff=handoff,
        repository_metadata=repo_metadata,
        source_paths=source_paths,
        previous_handoff_ref=previous_handoff_ref,
        previous_audit_ref=previous_audit_ref,
        now=now,
    )
    try:
        persistence = persist_task_session_state(
            state_root=state,
            expected_head=expected_state_head,
            repository_id=REPOSITORY_ID,
            issue_number=issue["number"],
            project_id=PROJECT_ID,
            manifest_sha256=binding["manifest_sha256"],
            source_revision=base_sha,
            task_id=task["task_id"],
            handoff_ref=session["handoff_ref"],
            audit_ref=session["audit_ref"],
            push=True,
        )
    except SessionPersistenceError as exc:
        bundle = None
        if recovery_bundle_path is not None:
            bundle = _create_recovery_bundle(state, expected_state_head, recovery_bundle_path)
        return {
            "status": "persistence_failed",
            "project_id": PROJECT_ID,
            "repository_id": REPOSITORY_ID,
            "task_id": task["task_id"],
            "issue_number": issue["number"],
            "error": str(exc),
            "local_state_commit": _git(state, "rev-parse", "HEAD"),
            "recovery_bundle": bundle,
            "code_executed": False,
            "patch_applied": False,
        }
    return {
        "status": "human_session_prepared",
        "project_id": PROJECT_ID,
        "repository_id": REPOSITORY_ID,
        "task_id": task["task_id"],
        "issue_number": issue["number"],
        "base_sha": base_sha,
        "workspace": session["workspace"],
        "context_sha256": session["context_sha256"],
        "handoff_ref": session["handoff_ref"],
        "audit_ref": session["audit_ref"],
        "inbox_update": session["inbox_update"],
        "persistence": persistence,
        "context": session["context"],
        "code_executed": False,
        "patch_applied": False,
        "committed": True,
        "pushed": persistence.get("pushed") is True,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-root", required=True)
    parser.add_argument("--state-root", required=True)
    parser.add_argument("--central-code-root", required=True)
    parser.add_argument("--event-file", required=True)
    parser.add_argument("--lease-artifact", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--run-id", required=True, type=int)
    parser.add_argument("--run-attempt", required=True, type=int)
    parser.add_argument("--recovery-bundle")
    args = parser.parse_args(argv)
    try:
        event = json.loads(Path(args.event_file).read_text(encoding="utf-8"))
        artifact = json.loads(Path(args.lease_artifact).read_text(encoding="utf-8"))
        now = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
        result = prepare_and_persist_session(
            project_root=args.project_root, state_root=args.state_root,
            central_code_root=args.central_code_root,
            event=event, lease_artifact=artifact,
            expected_run_id=args.run_id, expected_run_attempt=args.run_attempt, now=now,
            recovery_bundle_path=args.recovery_bundle,
        )
        target = Path(args.output)
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_suffix(target.suffix + ".tmp")
        temporary.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        temporary.replace(target)
    except (OSError, UnicodeError, json.JSONDecodeError, HesabgarSessionDeliveryError,
            HesabgarLeaseAdapterError, TaskSessionError, SessionPersistenceError) as exc:
        parser.error(str(exc))
    print("Hesabgar session delivery status: " + result["status"] + ".")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
