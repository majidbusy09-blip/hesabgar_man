# Next Steps — حسابگر من

## Priority 1 — complete multi-project delivery integration
1. **Data-only intake is implemented and verified.** JET VPN Issue #178 initial/replay runs `47350326013` / `47350413762`; Hesabgar Issue #49 initial/replay runs `47350333241` / `47350419883`. Both projects have one canonical central inbox record; identical replay returns `already_ingested` without another commit. Do not repeat these tests unless source SHA or evidence changes.
2. **Hesabgar contract adapter and shared transport wrapper are implemented and verified.** PRs #51, #52, and #53 add immutable project binding, a Hesabgar-only lock namespace, canonical schema-2 lease preservation (including `claimed_at`), schema-3 handoff validation, lifecycle denial while registered, and a guarded call to the central GitHub-ref transport. Nineteen tests pass, including a local bare-remote integration fixture. No real GitHub lease was claimed.
3. Implement the Hesabgar Issue-comment lease workflow. It must resolve the task and project only through the pinned central registry, verify trusted author/Issue/label, call the adapter guard before transport, and create a schema-3 handoff artifact only after a real lease is permitted. Keep the workflow fail-closed while lifecycle is `registered`; do not test by claiming a real lease.
4. Integrate central `task_session` and `session_state_persistence` into controlled caller workflows. Integrate JET VPN and Hesabgar separately. Preserve per-Issue serialization, exact expected-head checks, content-addressed handoff/audit records, fast-forward-only persistence, and explicit approval boundaries.
5. Complete runtime source-index artifact provisioning/retrieval and freshness enforcement. Keep `source_index.strategy=none` until proven against the exact pinned project revision.
6. Prove full end-to-end isolation across both repositories: project/repository IDs, manifests, context, caches, indexes, leases, artifacts, audit records, and distinct toolchains.
7. Complete safe candidate-workspace recovery. Resume only clean branches at the exact lease base; refuse dirty or advanced work without overwriting it.
8. Complete patch intake → explicit approval → project-specific exact-head verification → reviewable PR → audit/memory closure. No implicit patch application or merge.
9. Keep both projects `registered` until readiness evidence is complete and activation is separately reviewed. Do not invoke a model API, change signing, publish a release, or deploy as part of these steps.
10. Complete manual Android installation and device acceptance. Record device model, Android version, build identifier, and actual pass/fail observations.
11. Preserve app version `1.0.12+13`; no version increment, signing change, GitHub Release, or store upload without a separate explicit owner decision.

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
