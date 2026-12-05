# Next Steps — حسابگر من

## Priority 1 — complete multi-project delivery integration
1. **Data-only intake is implemented and verified.** JET VPN Issue #178 initial/replay runs `47350326013` / `47350413762`; Hesabgar Issue #49 initial/replay runs `47350333241` / `47350419883`. Both projects have one canonical central inbox record; identical replay returns `already_ingested` without another commit. Do not repeat unless source SHA/evidence changes.
2. **Shared lease contract and Hesabgar adapter are implemented and fixture-verified.** The adapter binds immutable project/repository/manifest identity, preserves the canonical lease record and `claimed_at`, uses the central GitHub-ref transport, and has a local bare-remote integration test. Grok-owned v2 tasks are supported; legacy v1 compatibility remains restricted.
3. **Hesabgar Issue-comment workflow and central session persistence are wired.** Trusted owner/member/collaborator comments on open `agent-task` Issues can use the fixed `/jet-agent` command. The workflow is serialized per Issue, pinned to central code, and gated by the trusted manifest lifecycle. For an active project it creates a schema-3 handoff with Issue/run provenance, checks the task-inbox registry snapshot against central code, prepares a bounded context from the exact leased base, calls central `task_session`, and persists only the canonical inbox/handoff/audit delta through fast-forward-only `session_state_persistence`.
4. **Do not activate or claim a real lease yet.** The central Hesabgar manifest is still `registered`; the live workflow therefore returns `blocked` before transport. The active path is fixture-tested, not live-accepted. Activation requires a separate readiness review and explicit approval.
5. Before activation, ensure the central `task-inbox` branch remains synchronized with the central schema/manifest snapshot. The workflow compares all manifest digests and the schema across the read-only pinned code checkout and writable state checkout; any mismatch blocks preparation. Do not bypass this guard.
6. Complete end-to-end active-path acceptance only after the separate activation approval: controlled test Issue, lease claim/renew/release, handoff provenance, task-session workspace, central inbox/handoff/audit persistence, exact-head replay, and recovery-bundle behavior. No model invocation or source execution is part of this test.
7. Complete the later patch lifecycle: explicit patch approval → project-specific exact-head verification → reviewable PR → audit/memory closure. No implicit patch application or merge.
8. Preserve project isolation across JET VPN and Hesabgar: project IDs, manifests, context, caches, source indexes, leases, artifacts, and audit chains must remain disjoint.
9. **Manual Android installation/device acceptance: owner-confirmed on 2026-12-05.** The owner confirmed installation and working operation. Device model, Android version, build identifier, and detailed test observations were not supplied; do not invent them.
10. Preserve app version `1.0.12+13`; no version increment, signing change, GitHub Release, or store upload without a separate explicit owner decision.

## Priority 2 — calculator correctness
1. Add focused regression coverage for inverse-trigonometric functions and DEG/RAD round trips, including `sin(asin(0.5))`.
2. Verify parsing, display rounding, and internal numeric precision remain separate.
3. Keep accounting-mode behavior covered independently from the scientific calculator.

## Priority 3 — checks and finance tools
1. Continue the professional «چک‌های من» workflow with check date as the primary date and issue date optional.
2. Keep branch/account fields out unless a later product decision explicitly adds them.
3. Preserve clear status transitions such as passed/settled and returned.
4. Verify local reminders, notification routing, and stable notification IDs across app restarts.
5. Preserve local-first storage and test migrations/backward compatibility.

## Priority 4 — maintainability
1. Gradually extract calculator and finance logic from the large `features.dart` module when changes justify it.
2. Expand meaningful widget tests beyond the existing placeholder.
3. Keep the Persian-first RTL experience and existing data intact.
4. Preserve the current version unless the owner explicitly requests a version change.

## Owner-side acceptance
Manually test installation, calculator modes, finance calculations, check reminders/notifications, calendar navigation, and data persistence on an Android device. CI passes and generated APK/AAB artifacts do not substitute for device acceptance.


## Additional pre-lease safety gate — 2026-12-04
Hesabgar PR #66 adds a mandatory preflight before the shared lease transport: the writable task-inbox schema and full manifest digest set must match pinned central code, and the exact canonical inbox record must be eligible and bound to the same project/repository/manifest/task/Issue. Queue/session state must be valid for claim, renew, or release. This closes the orphaned-lock risk where a lease could previously be acquired before session preparation discovered a stale or ineligible inbox. Exact-head suite: 33 tests passed. This does not activate the project or claim a real lease.


## Next readiness gate — 2026-12-05
The Android APK/AAB build is now verified successful on main (run 47424408194), and both artifacts are retained by Actions. Do not equate this with a published release or manual device acceptance. Remaining before activation: an authorized maintainer must attest branch protections/rulesets and the least-privilege scope of `JET_AI_CONTROL_PLANE_WRITE_TOKEN`; then obtain separate explicit approval for a controlled active-path smoke test. Keep lifecycle `registered` until those gates are satisfied.


## Next technical gate — 2026-12-05
The fully local session-delivery integration harness is now implemented and merged in PR [#72](https://github.com/majidbusy09-blip/hesabgar_man/pull/72). Exact-head run [47468887871](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47468887871) passed all 41 adapter/session tests, including two new integration tests that invoke the actual caller, central task-session, and persistence functions against temporary repositories and a local bare remote. The success path verifies canonical inbox/handoff/audit persistence and a direct-child fast-forward push; the race path verifies non-fast-forward refusal and a valid recovery bundle. This gate is complete; do not repeat unless source SHA or evidence changes.

Remaining before any activation: authorized maintainer attestation of repository branch protections/rulesets; least-privilege verification of the GitHub repository-access credential; and separate explicit owner approval for one controlled active-path smoke test. Both project lifecycles remain `registered`.


## Owner acceptance recorded — 2026-12-05
The project owner explicitly confirmed that the Android application was installed and its operation was accepted. This closes the owner-side installation/operation acceptance item. No device model, Android version, build identifier, or per-feature test matrix was provided, so those details remain unspecified. This does not constitute a public release or authorize project activation, a real lease, or deployment.


## Read-only state and activation boundary recheck — 2026-12-05
Control-plane `main` and `task-inbox` currently contain byte-identical schema, registry, and both project manifests. Hesabgar Issue #49 remains `awaiting_activation` with `implementation_eligible=false`; no lease-lock branch or session exists. Both projects remain `registered`. External evidence still required: authorized branch-protection/ruleset attestation and least-privilege verification of the central GitHub credential. A controlled active-path smoke test requires separate explicit owner approval.
