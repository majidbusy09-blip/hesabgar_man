# Next Steps — حسابگر من

## Priority 1 — complete multi-project delivery integration
1. **Data-only intake is implemented and verified.** JET VPN Issue #178 initial/replay runs `47350326013` / `47350413762`; Hesabgar Issue #49 initial/replay runs `47350333241` / `47350419883`. Both projects have exactly one canonical central inbox record, and identical replay returns `already_ingested` without another commit. Do not repeat these tests unless source SHA or evidence changes.
2. Implement and fixture-test a Hesabgar project-bound lease/session adapter. Bind every record to project ID `hesabgar-man`, repository ID `1423683236`, the current manifest digest, exact task ID, and exact pinned base SHA. Preserve the original canonical lease record, including `claimed_at`; use atomic GitHub ref compare-and-swap. No real lease claim while lifecycle remains `registered`.
3. Integrate central `task_session` and `session_state_persistence` into controlled caller workflows only after adapter fixtures pass. Integrate JET VPN and Hesabgar in separate reviewed PRs. Preserve per-Issue serialization, exact-head checks, fast-forward-only persistence, and explicit approval boundaries.
4. Complete runtime source-index artifact provisioning/retrieval and freshness enforcement. Keep `source_index.strategy=none` until this is proven against the exact pinned project revision.
5. Prove full end-to-end isolation across both repositories: project/repository IDs, manifests, context, caches, indexes, leases, artifacts, audit records, and distinct toolchains.
6. Complete safe candidate-workspace recovery. Resume only clean branches at the exact lease base; refuse dirty or advanced work without overwriting it.
7. Complete patch intake → explicit approval → project-specific exact-head verification → reviewable PR → audit/memory closure. No implicit patch application or merge.
8. Keep both projects `registered` until readiness evidence is complete and activation is separately reviewed. Do not invoke a model API, change signing, publish a release, or deploy as part of these steps.
9. Complete manual Android installation and device acceptance. Record device model, Android version, build identifier, and actual pass/fail observations.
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
