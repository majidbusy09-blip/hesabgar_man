"""Hesabgar-specific guard around the shared JET AI lease/handoff contract.

This module is intentionally data-only. It validates a task against the trusted
central registry and validates canonical lease transport, but it does not
claim, renew, or release a GitHub lease and does not execute application code.
"""
from __future__ import annotations

from datetime import datetime, timezone
import re
from pathlib import Path
from typing import Any

from jet_ai_control_plane.github_issue_intake import (
    IntakeError,
    load_project_configuration,
    validate_task_project_binding,
)
from jet_ai_control_plane.github_lease import (
    LeaseError,
    lock_branch,
    validate_lease,
)
from jet_ai_control_plane.handoff_contract import (
    HandoffContractError,
    validate_schema3_handoff,
)
from jet_ai_control_plane.project_registry import (
    ProjectRegistryError,
    ensure_implementation_eligible,
)

PROJECT_ID = "hesabgar-man"
REPOSITORY_ID = "1423683236"
REPOSITORY_FULL_NAME = "majidbusy09-blip/hesabgar_man"
DEFAULT_BRANCH = "main"
MANIFEST_SCHEMA_VERSION = 1
MANIFEST_SHA256 = "61b32465f7c0c8d5eff28523bda66c217c2ef481936cc6188ab2820d8b91306e"
SHA_RE = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
TASK_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{2,63}$")


class HesabgarLeaseAdapterError(ValueError):
    """A Hesabgar task/lease failed its project-specific safety contract."""


def resolve_hesabgar_context(
    *, central_root: str | Path, task: Any, repository_metadata: Any
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Resolve the project only from the checked-out, trusted central registry."""
    try:
        schema, manifests = load_project_configuration(Path(central_root))
        binding = validate_task_project_binding(
            task,
            repository_metadata,
            schema=schema,
            project_manifests=manifests,
            require_active=False,
        )
    except (OSError, IntakeError) as exc:
        raise HesabgarLeaseAdapterError(
            "Task could not be bound to the trusted central project registry."
        ) from exc

    matches = [
        item for item in manifests
        if isinstance(item, dict) and item.get("project_id") == PROJECT_ID
    ]
    if len(matches) != 1:
        raise HesabgarLeaseAdapterError(
            "The central registry must contain exactly one Hesabgar manifest."
        )
    manifest = matches[0]
    repository = manifest.get("repository")
    expected = {
        "project_id": PROJECT_ID,
        "repository_id": REPOSITORY_ID,
        "repository_full_name": REPOSITORY_FULL_NAME,
        "default_branch": DEFAULT_BRANCH,
        "manifest_schema_version": MANIFEST_SCHEMA_VERSION,
        "manifest_sha256": MANIFEST_SHA256,
    }
    if binding != expected:
        raise HesabgarLeaseAdapterError(
            "Hesabgar project binding differs from its pinned identity or manifest digest."
        )
    if (
        not isinstance(repository, dict)
        or str(repository_metadata.get("id")) != REPOSITORY_ID
        or repository_metadata.get("full_name") != REPOSITORY_FULL_NAME
        or repository.get("repository_id") != REPOSITORY_ID
        or repository.get("full_name") != REPOSITORY_FULL_NAME
        or repository.get("default_branch") != DEFAULT_BRANCH
        or manifest.get("schema_version") != MANIFEST_SCHEMA_VERSION
    ):
        raise HesabgarLeaseAdapterError(
            "Live GitHub repository metadata does not match Hesabgar's immutable identity."
        )
    return manifest, dict(binding)


def authorize_lease_operation(
    *, manifest: dict[str, Any], binding: dict[str, Any], operation: str
) -> None:
    """Fail closed until the central registry explicitly activates this project."""
    if operation not in {"claim", "renew", "release"}:
        raise HesabgarLeaseAdapterError("Unsupported lease operation.")
    if binding.get("project_id") != PROJECT_ID or binding.get("repository_id") != REPOSITORY_ID:
        raise HesabgarLeaseAdapterError("Lease operation is not bound to Hesabgar.")
    if manifest.get("lifecycle") != "active":
        raise HesabgarLeaseAdapterError(
            "Hesabgar is registered, not active; real lease operations are disabled."
        )
    try:
        ensure_implementation_eligible(manifest)
    except ProjectRegistryError as exc:
        raise HesabgarLeaseAdapterError(
            "Central project registry does not authorize implementation."
        ) from exc


def execute_lease_operation(
    *,
    manifest: dict[str, Any],
    binding: dict[str, Any],
    operation: str,
    task_id: str,
    owner: str,
    claim_id: str,
    token: str,
    now: str,
    base_sha: str | None = None,
    duration_minutes: int = 60,
    previous_claim_id: str | None = None,
) -> dict[str, Any]:
    """Call the shared GitHub-ref transport only after the central lifecycle gate."""
    checked_binding = validate_lease_binding(binding)
    authorize_lease_operation(
        manifest=manifest, binding=checked_binding, operation=operation
    )
    if not isinstance(task_id, str) or not TASK_ID_RE.fullmatch(task_id):
        raise HesabgarLeaseAdapterError("Task ID is malformed.")
    if owner not in {"chatgpt", "grok", "human"}:
        raise HesabgarLeaseAdapterError("Lease owner is not supported by the shared contract.")
    if not isinstance(claim_id, str) or not re.fullmatch(r"[a-f0-9]{16,64}", claim_id):
        raise HesabgarLeaseAdapterError("Claim ID must be 16-64 lowercase hexadecimal characters.")
    if not isinstance(token, str) or not token.strip():
        raise HesabgarLeaseAdapterError("A GitHub token is required by the shared transport.")
    if not isinstance(now, str):
        raise HesabgarLeaseAdapterError("A timezone-aware operation timestamp is required.")
    _utc(now, "Operation time")
    if operation == "claim":
        if not isinstance(base_sha, str) or not SHA_RE.fullmatch(base_sha):
            raise HesabgarLeaseAdapterError("A full pinned base SHA is required for a new claim.")
    elif operation == "renew":
        if previous_claim_id is None or not re.fullmatch(r"[a-f0-9]{16,64}", previous_claim_id):
            raise HesabgarLeaseAdapterError("Renewal requires the previous active claim ID.")
        if base_sha is not None:
            raise HesabgarLeaseAdapterError("Renewal must inherit the existing pinned base SHA.")
    elif operation != "release":
        raise HesabgarLeaseAdapterError("Unsupported lease operation.")

    from jet_ai_control_plane.github_lease_git import (
        LeaseGitError,
        claim_or_renew,
        release,
    )

    try:
        if operation in {"claim", "renew"}:
            result = claim_or_renew(
                operation=operation,
                task_id=task_id,
                owner=owner,
                claim_id=claim_id,
                base_sha=base_sha,
                duration_minutes=duration_minutes,
                now=now,
                repository=REPOSITORY_FULL_NAME,
                token=token,
                previous_claim_id=previous_claim_id,
                project_binding=checked_binding,
            )
        else:
            result = release(
                task_id=task_id,
                owner=owner,
                claim_id=claim_id,
                now=now,
                repository=REPOSITORY_FULL_NAME,
                token=token,
                project_binding=checked_binding,
            )
    except (LeaseGitError, LeaseError) as exc:
        raise HesabgarLeaseAdapterError("Shared GitHub lease transport failed closed.") from exc

    if not isinstance(result, dict) or not isinstance(result.get("record"), dict):
        raise HesabgarLeaseAdapterError("Shared transport did not return the canonical lease record.")
    try:
        record = validate_lease(result["record"])
    except LeaseError as exc:
        raise HesabgarLeaseAdapterError("Shared transport returned an invalid canonical lease.") from exc
    if (
        record != result["record"]
        or record.get("task_id") != task_id
        or record.get("project_binding") != checked_binding
        or result.get("task_id") != task_id
        or result.get("project_binding") != checked_binding
        or result.get("owner") != owner
        or result.get("claim_id") != claim_id
        or result.get("status") != record.get("status")
        or result.get("lock_branch") != lease_namespace(task_id=task_id, binding=checked_binding)[0]
        or result.get("verified") is not True
        or not isinstance(result.get("lock_commit"), str)
        or not SHA_RE.fullmatch(result["lock_commit"])
    ):
        raise HesabgarLeaseAdapterError("Shared transport result differs from the canonical Hesabgar lease.")
    if operation in {"claim", "renew"} and (
        record.get("status") != "active"
        or result.get("base_sha") != record.get("base_sha")
        or result.get("expires_at") != record.get("expires_at")
    ):
        raise HesabgarLeaseAdapterError("Claim/renew transport summary differs from the canonical active lease.")
    if operation == "release" and record.get("status") != "released":
        raise HesabgarLeaseAdapterError("Release transport did not return a released lease.")
    return result


def lease_namespace(*, task_id: str, binding: dict[str, Any]) -> tuple[str, str]:
    """Return deterministic project-isolated remote ref and record path."""
    if not isinstance(task_id, str) or not TASK_ID_RE.fullmatch(task_id):
        raise HesabgarLeaseAdapterError("Task ID is malformed.")
    try:
        checked = validate_lease_binding(binding)
        branch = lock_branch(task_id, checked)
    except (LeaseError, HesabgarLeaseAdapterError) as exc:
        raise HesabgarLeaseAdapterError("Cannot derive a trusted Hesabgar lease namespace.") from exc
    path = (
        ".agent-locks/projects/"
        + PROJECT_ID + "/" + REPOSITORY_ID + "/" + task_id + ".json"
    )
    return branch, path


def validate_lease_binding(binding: Any) -> dict[str, Any]:
    from jet_ai_control_plane.project_namespace import (
        ProjectNamespaceError,
        validate_project_binding,
    )

    try:
        checked = validate_project_binding(binding)
    except ProjectNamespaceError as exc:
        raise HesabgarLeaseAdapterError("Canonical project binding is invalid.") from exc
    if (
        checked.get("project_id") != PROJECT_ID
        or checked.get("repository_id") != REPOSITORY_ID
        or checked.get("repository_full_name") != REPOSITORY_FULL_NAME
        or checked.get("default_branch") != DEFAULT_BRANCH
        or checked.get("manifest_schema_version") != MANIFEST_SCHEMA_VERSION
        or checked.get("manifest_sha256") != MANIFEST_SHA256
    ):
        raise HesabgarLeaseAdapterError("Cross-project or stale Hesabgar binding rejected.")
    return checked


def _utc(value: Any, label: str) -> datetime:
    if not isinstance(value, str):
        raise HesabgarLeaseAdapterError(label + " must be ISO-8601 text.")
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise HesabgarLeaseAdapterError(label + " is invalid.") from exc
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise HesabgarLeaseAdapterError(label + " must include a timezone.")
    return parsed.astimezone(timezone.utc)


def build_schema3_handoff(
    *,
    task: Any,
    binding: Any,
    operation: str,
    lease_result: Any,
    manifest: dict[str, Any],
    now: str,
    provenance: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Build a canonical schema-3 handoff without reconstructing the lease record."""
    checked_binding = validate_lease_binding(binding)
    authorize_lease_operation(
        manifest=manifest, binding=checked_binding, operation=operation
    )
    if not isinstance(task, dict) or task.get("schema_version") != 2:
        raise HesabgarLeaseAdapterError("A validated schema-2 task is required.")
    if task.get("project_binding") != checked_binding:
        raise HesabgarLeaseAdapterError("Task project binding differs from the trusted Hesabgar binding.")
    task_id = task.get("task_id")
    if not isinstance(task_id, str) or not TASK_ID_RE.fullmatch(task_id):
        raise HesabgarLeaseAdapterError("Task ID is malformed.")
    if not isinstance(lease_result, dict):
        raise HesabgarLeaseAdapterError("Lease transport result must be an object.")
    required = {
        "task_id", "owner", "claim_id", "status", "base_sha", "expires_at",
        "record", "lock_branch", "lock_commit", "verified", "project_binding",
    }
    if set(lease_result) != required:
        raise HesabgarLeaseAdapterError("Lease transport result has missing or unexpected fields.")
    try:
        record = validate_lease(lease_result["record"])
    except LeaseError as exc:
        raise HesabgarLeaseAdapterError(
            "Transport must include the complete canonical lease record."
        ) from exc
    # Requiring equality prevents the adapter from silently normalizing/rebuilding
    # the source record; in particular, the original claimed_at must survive intact.
    if record != lease_result["record"]:
        raise HesabgarLeaseAdapterError("Lease record is not in canonical form.")
    expected_branch, _ = lease_namespace(task_id=task_id, binding=checked_binding)
    if (
        record.get("schema_version") != 2
        or record.get("task_id") != task_id
        or record.get("project_binding") != checked_binding
        or record.get("status") != "active"
        or record.get("base_sha") != lease_result.get("base_sha")
        or record.get("owner") != lease_result.get("owner")
        or record.get("claim_id") != lease_result.get("claim_id")
        or record.get("expires_at") != lease_result.get("expires_at")
        or lease_result.get("task_id") != task_id
        or lease_result.get("project_binding") != checked_binding
        or lease_result.get("status") != "active"
        or lease_result.get("verified") is not True
        or lease_result.get("lock_branch") != expected_branch
        or not isinstance(lease_result.get("lock_commit"), str)
        or not SHA_RE.fullmatch(lease_result["lock_commit"])
    ):
        raise HesabgarLeaseAdapterError("Lease summary does not match its canonical project-bound record.")
    if _utc(record["expires_at"], "Lease expiry") <= _utc(now, "Current time"):
        raise HesabgarLeaseAdapterError("Expired lease cannot create a task handoff.")
    _utc(record["claimed_at"], "Original claimed_at")
    handoff = {
        "handoff_schema": 3,
        "repository": REPOSITORY_FULL_NAME,
        "project_binding": checked_binding,
        "task": task,
        "lease": {
            "operation": operation,
            "task_id": task_id,
            "owner": record["owner"],
            "claim_id": record["claim_id"],
            "status": record["status"],
            "expires_at": record["expires_at"],
            "base_sha": record["base_sha"],
            "lock_branch": expected_branch,
            "lock_commit": lease_result["lock_commit"],
            "verified": True,
            "record": record,
        },
    }
    if provenance is not None:
        if not isinstance(provenance, dict) or set(provenance) != {
            "issue_number", "issue_url", "issue_body_sha256", "run_id", "run_attempt"
        }:
            raise HesabgarLeaseAdapterError("Handoff provenance fields are incomplete or unexpected.")
        issue_number = provenance.get("issue_number")
        run_id = provenance.get("run_id")
        run_attempt = provenance.get("run_attempt")
        issue_url = provenance.get("issue_url")
        body_digest = provenance.get("issue_body_sha256")
        if (
            isinstance(issue_number, bool) or not isinstance(issue_number, int) or issue_number < 1
            or isinstance(run_id, bool) or not isinstance(run_id, int) or run_id < 1
            or isinstance(run_attempt, bool) or not isinstance(run_attempt, int) or run_attempt < 1
            or issue_url != "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/" + str(issue_number)
            or not isinstance(body_digest, str) or not re.fullmatch(r"[0-9a-f]{64}", body_digest)
        ):
            raise HesabgarLeaseAdapterError("Handoff Issue/workflow provenance is malformed.")
        handoff.update({
            "handoff_id": "issue-" + str(issue_number) + "-run-" + str(run_id)
                + "-attempt-" + str(run_attempt),
            "source": "github-issue",
            "issue": {
                "number": issue_number,
                "url": issue_url,
                "body_sha256": body_digest,
            },
            "workflow": {
                "run_id": run_id,
                "run_attempt": run_attempt,
            },
        })
    try:
        validate_schema3_handoff(handoff, repository_full_name=REPOSITORY_FULL_NAME)
    except HandoffContractError as exc:
        raise HesabgarLeaseAdapterError("Shared schema-3 handoff contract rejected the result.") from exc
    return handoff
