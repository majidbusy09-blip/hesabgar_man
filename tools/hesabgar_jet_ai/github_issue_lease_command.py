"""Hesabgar's guarded Issue-comment lease entry point.

The command validates the event and trusted central project manifest. While the
project is registered it returns a blocked data-only result without calling the
GitHub lease transport. Active-project operations remain a separate approval
gate.
"""
from __future__ import annotations
import argparse, hashlib, json, os, re, subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from jet_ai_control_plane.github_issue_lease_command import IssueLeaseCommandError, build_issue_lease_request, parse_lease_comment
from jet_ai_control_plane.github_task_protocol import GitHubTaskError, validate_issue_body
from .lease_adapter import (
    HesabgarLeaseAdapterError, REPOSITORY_FULL_NAME, build_schema3_handoff,
    execute_lease_operation, resolve_hesabgar_context,
)
TRUSTED_ASSOCIATIONS = {"OWNER", "MEMBER", "COLLABORATOR"}

class HesabgarIssueLeaseError(ValueError):
    """A Hesabgar Issue-comment event is not a valid lease command."""

def _validate_event_envelope(event: Any):
    if not isinstance(event, dict) or event.get("action") != "created":
        raise HesabgarIssueLeaseError("Only newly created Issue comments are accepted.")
    issue, comment, repository = event.get("issue"), event.get("comment"), event.get("repository")
    if not isinstance(issue, dict) or issue.get("pull_request") is not None or issue.get("state") != "open":
        raise HesabgarIssueLeaseError("Only open GitHub Issues are eligible.")
    labels = issue.get("labels")
    if not isinstance(labels, list) or not any(isinstance(x, dict) and x.get("name") == "agent-task" for x in labels):
        raise HesabgarIssueLeaseError("Issue must carry the agent-task label.")
    if not isinstance(comment, dict) or comment.get("author_association") not in TRUSTED_ASSOCIATIONS:
        raise HesabgarIssueLeaseError("Only repository owners, members, or collaborators may operate leases.")
    if not isinstance(repository, dict) or repository.get("full_name") != REPOSITORY_FULL_NAME:
        raise HesabgarIssueLeaseError("Event repository is not the registered Hesabgar repository.")
    if not isinstance(comment.get("body"), str) or not comment["body"].startswith("/jet-agent "):
        raise HesabgarIssueLeaseError("A supported /jet-agent command is required.")
    if isinstance(issue.get("number"), bool) or not isinstance(issue.get("number"), int) or issue["number"] < 1:
        raise HesabgarIssueLeaseError("Issue number is invalid.")
    return issue, comment, repository

def _current_head() -> str:
    try:
        result = subprocess.run(["git", "rev-parse", "--verify", "HEAD^{commit}"], text=True, capture_output=True, check=False)
    except OSError as exc:
        raise HesabgarIssueLeaseError("Git executable could not be started.") from exc
    sha = result.stdout.strip()
    if result.returncode != 0 or not re.fullmatch(r"(?:[0-9a-f]{40}|[0-9a-f]{64})", sha):
        raise HesabgarIssueLeaseError("Could not resolve the checked-out default-branch commit.")
    return sha

def build_issue_lease_artifact(event: Any, *, central_root: str | Path, token: str, base_sha: str, now: str, run_id: int | None = None, run_attempt: int | None = None) -> dict[str, Any]:
    issue, comment, repository = _validate_event_envelope(event)
    try:
        task = validate_issue_body(issue.get("body"), repository_metadata=repository, allow_legacy_jet_vpn=False)
    except GitHubTaskError as exc:
        raise HesabgarIssueLeaseError("Issue task payload is invalid.") from exc
    if task.get("schema_version") != 2:
        raise HesabgarIssueLeaseError("Hesabgar requires a schema-2 project-bound task.")
    manifest, binding = resolve_hesabgar_context(central_root=central_root, task=task, repository_metadata=repository)
    command = parse_lease_comment(comment.get("body"))
    # Registered is a deliberate stop point: never call the transport or prepare a workspace.
    if manifest.get("lifecycle") != "active":
        return {
            "status": "blocked", "reason": "project_not_active",
            "project_id": binding["project_id"], "repository_id": binding["repository_id"],
            "manifest_sha256": binding["manifest_sha256"], "project_lifecycle": manifest.get("lifecycle"),
            "operation": command["operation"], "task_id": task["task_id"],
            "issue_number": issue["number"], "lease_claimed": False,
            "model_called": False, "source_executed": False,
        }
    try:
        request = build_issue_lease_request(event)
    except IssueLeaseCommandError as exc:
        raise HesabgarIssueLeaseError("Trusted Issue lease-command validation failed.") from exc
    if (request.get("repository") != REPOSITORY_FULL_NAME or request.get("task_id") != task.get("task_id")
        or request.get("project_binding") != binding or request.get("command") != command):
        raise HesabgarIssueLeaseError("Issue request differs from the trusted Hesabgar task binding.")
    result = execute_lease_operation(
        manifest=manifest, binding=binding, operation=command["operation"],
        task_id=task["task_id"], owner=command["owner"], claim_id=command["claim_id"],
        token=token, now=now, base_sha=base_sha if command["operation"] == "claim" else None,
        duration_minutes=command.get("duration_minutes", 60),
        previous_claim_id=command.get("previous_claim_id"),
    )
    artifact = {
        "status": "verified", "operation": command["operation"], "task_id": task["task_id"],
        "issue_number": issue["number"], "issue_url": issue.get("html_url"), "result": result,
        "lease_claimed": command["operation"] in {"claim", "renew"},
        "model_called": False, "source_executed": False,
    }
    if command["operation"] in {"claim", "renew"}:
        if isinstance(issue.get("body"), str):
            body_digest = hashlib.sha256(issue["body"].encode("utf-8")).hexdigest()
        else:
            raise HesabgarIssueLeaseError("Issue body is required for handoff provenance.")
        artifact["handoff"] = build_schema3_handoff(
            task=task, binding=binding, operation=command["operation"],
            lease_result=result, manifest=manifest, now=now,
            provenance={
                "issue_number": issue["number"],
                "issue_url": "https://github.com/" + REPOSITORY_FULL_NAME + "/issues/" + str(issue["number"]),
                "issue_body_sha256": body_digest,
                "run_id": run_id,
                "run_attempt": run_attempt,
            },
        )
    return artifact

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--event-file", required=True)
    parser.add_argument("--central-root", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)
    try:
        event = json.loads(Path(args.event_file).read_text(encoding="utf-8"))
        token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
        now = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
        body = event.get("comment", {}).get("body", "") if isinstance(event, dict) else ""
        command = parse_lease_comment(body) if isinstance(body, str) and body.startswith("/jet-agent ") else {}
        base_sha = _current_head() if command.get("operation") == "claim" else ""
        run_id = int(os.environ.get("GITHUB_RUN_ID", "0"))
        run_attempt = int(os.environ.get("GITHUB_RUN_ATTEMPT", "0"))
        artifact = build_issue_lease_artifact(
            event, central_root=args.central_root, token=token, base_sha=base_sha, now=now,
            run_id=run_id, run_attempt=run_attempt,
        )
        target = Path(args.output)
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_suffix(target.suffix + ".tmp")
        temporary.write_text(json.dumps(artifact, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        temporary.replace(target)
    except (OSError, UnicodeError, json.JSONDecodeError, HesabgarIssueLeaseError,
            HesabgarLeaseAdapterError, IssueLeaseCommandError) as exc:
        parser.error(str(exc))
    print("Hesabgar lease command status: " + artifact["status"] + ".")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
