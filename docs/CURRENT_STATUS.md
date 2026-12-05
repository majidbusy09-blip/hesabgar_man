# Current Status — حسابگر من

## Verified baseline
- Target repository: `majidbusy09-blip/hesabgar_man` (immutable GitHub repository ID: `1423683236`).
- Default branch: `main`.
- Current main commit: `5d19a5a234df0aee2208e333b604e5bfc7e79443` (PR #46 routes task intake through the independent central control plane).
- Current application-source baseline: `b140ddc4e9117ab47efd358cda330fe100e85192` (PR #12; subsequent PRs #13–#18 changed documentation or CI/workflow configuration only).
- App version in `pubspec.yaml`: `1.0.12+13` (unchanged).
- Package: `hesabgar_man`.
- Dedicated validation workflow pins Flutter `3.50.1`; Dart version is the SDK bundled with that pinned Flutter release.
- Reviewed `pubspec.lock` is committed. Its SHA-256 is `5e758df74d809f0b11c56f834364456d16d7d1bf48534312bc08dd84fa542cac`.

## Latest verified checkpoint — 2026-11-26
- Target PR #30 (separate least-privilege token documentation) passed exact-head Project Validation run [`45690735051`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45690735051) and merged as `76c26c6247873228745c45aad5c3df194669054c`.
- Post-merge validation [`45740186844`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45740186844) and APK/AAB build [`45740186841`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45740186841) were running on this exact main SHA when this checkpoint was recorded.
- The two required credentials are separate: target secret `JET_AI_CENTRAL_DISPATCH_TOKEN` is scoped only to central-repository `Contents: write`; central secret `JET_AI_CROSS_REPO_READ_TOKEN` is scoped only to registered target repositories' `Actions: read` and `Issues: read`. Neither credential is present yet.
- The final read-only intake test passed, but central dispatch was skipped because the target dispatch secret is absent. No central inbox record, lease, model call, or implementation dispatch exists.
- Keep lifecycle `registered`, `source_index.strategy=none`, and app version `1.0.9+10`. Runtime source-index provisioning, two-repository end-to-end isolation, reusable lease/handoff, and manual Android device acceptance remain open gates.

## Repository structure and release safety
- Application source: `lib/`; automated tests: `test/`.
- Build workflow: `.github/workflows/build.yml`.
- Dedicated validation workflow: `.github/workflows/project-validation.yml`.
- Ordinary builds may produce APK/AAB workflow artifacts. GitHub Release publication is a separate manual-only job on `main`, requiring `workflow_dispatch` with `publish_release=true`.
- No app version increment, signing change, store upload, production change, or GitHub Release publication was performed.

## Test inventory
- Calculator logic tests.
- Accounting logic tests.
- Calendar recurrence and storage tests.
- Category and expense model tests.
- Finance logic tests.
- Check model and finance tests.
- Report logic tests.
- A placeholder widget test remains; it is not evidence of broad widget-level coverage.

## CI and source-index verification
- PR #10 committed the CI-resolved dependency lockfile.
- PR #11 reconciled project documentation.
- PR #12 strengthened project-bound source-index freshness and identity checks and was merged as `9b5b324e197d806afa7365abe360c972dbeaf13a`.
- Post-merge Project Validation run [`45665085754`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45665085754) succeeded on the current main SHA. It generated the project-bound resolved index and critical-path report, verified exact source/repository/project bindings and tracked-file fingerprints, smoke-tested central Task Intelligence against the real artifacts, and passed static analysis and Flutter tests.
- Post-merge APK/AAB build run [`45665085751`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45665085751) succeeded on the same SHA.
- Available, unexpired workflow artifacts:
  - APK: 31,256,270 bytes; SHA-256 `65578700d44e2bfaf4b31ac7458105b9690b2904d90d857a0ceca2aa1da37b73`.
  - AAB: 64,207,679 bytes; SHA-256 `a41443b46c2770019d42cd526250c9efce2e22a6cd86ca5d3e3ebe1c75953ed5`.
- The manual GitHub Release job was skipped; these are CI artifacts, not a published release.
- Documentation reconciliation PR #13 merged as `423e45439fd6dbe0744c93eefc336161f16ed119`, followed by documentation-only PR #14; neither changed application source.
- Post-merge Project Validation run [`45670351627`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45670351627) and APK/AAB build run [`45670351687`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45670351687) both succeeded on the exact PR #14 main commit.
- Latest build on the pre-deduplication main checkpoint: run [`45677317842`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45677317842) succeeded on SHA `a8f8ca8edaab67217e0779c0579a1a703f07ac32`. Unexpired artifacts: APK 31,256,257 bytes, digest `sha256:291cab4e9f1a703f5f942da0c420b3eafe409a82d0aa5219ec99994e93541bbc`; AAB 64,207,679 bytes, digest `sha256:102af867f1f118ba0074bcb43b1b74fc3c20ebc238dddce70dad1e87cdeb1c22`. The post-PR #18 build on main SHA `530daceeaea180c9d2e4a3d333e3981a3dddbaad` is tracked separately below.
- Earlier index statistics (6 Dart files, 1,637 declarations, 9,205 call sites, 9,094 resolved calls, 111 unresolved calls, 1,524 internal edges, zero analyzer errors) belong to an earlier pinned source revision and must not be presented as current measurements.

## Latest target-side verification after intake workflow merge
- Target PR #15 merged as `7b008f8c5fb493db40ba04ad0d3c556176085471`; the project validation run [`45675484236`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45675484236) passed on that exact SHA.
- Post-merge APK/AAB build [`45675484248`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45675484248) also passed. The latest APK and AAB digests are recorded above.
- The reusable issue-intake workflow is configured in the target repository and calls the central reusable workflow at a pinned workflow commit. Its live Issue-triggered execution has now been verified; the registered-project read-only result and caller contract passed.
- The central Hesabgar manifest now protects `.github/workflows/agent-task-intake.yml`. Its digest changed when that protected path was added; new v2 task payloads must use the current central manifest digest.
- The workflow's only permissions are `contents: read` and `issues: read`. A live Issue event produced a `validated-awaiting-activation` artifact; it did not claim a lease, invoke a model, dispatch an agent, or upload source.

## Read-only cross-repository task intake
- Central reusable workflow PR #130 merged as `7b2d7dab0d374eed2d0d6745546f4bc2f6e266a0`. It supports a target repository calling trusted central intake tooling while preserving the target repository as the event/source context.
- The target-side caller workflow is merged and has only `contents: read` and `issues: read` permissions. Target PR #18 also added `.github/workflows/agent-task-intake.yml` to the project-validation path filters.
- A registered project may receive a validated task artifact with status `validated-awaiting-activation`; this is an inbox record only. It does not claim a lease, start an agent, call a model, or upload source.
- Lease claims and implementation handoffs still require `lifecycle=active`; Hesabgar remains registered and is not implementation-enabled.

## JET AI onboarding and remaining acceptance
- Central project manifest remains `lifecycle=registered`; `source_index.strategy=none` is intentionally unchanged.
- CI now proves project-bound generation and Task Intelligence consumption for the Hesabgar checkout. This does **not** yet prove that the central orchestrator automatically provisions or retrieves fresh artifacts during every runtime task.
- Project-scoped context cache is wired into task preparation; tests cover namespace separation, source/input drift, corruption rejection, and cache-hit/rebuild behavior. Handoff revalidation rebuilds context from the pinned Git tree rather than trusting the cache.
- Central namespace and file-I/O hardening passed exact-head validation.
- Remaining gates: automatic runtime index provisioning/retrieval with freshness enforcement; automatic, idempotent ingestion of target intake artifacts into a durable central task record/queue; end-to-end two-repository checkout/lease/handoff isolation and differing toolchain verification (namespace/cache isolation is already covered by central PR #128); and manual Android installation/device acceptance by the owner. CI success is not device acceptance.
- Keep version `1.0.9+10`; do not publish a Release, change signing, or upload to a store without a separate explicit decision.


## Live Issue intake evidence and duplicate-event hardening
- Temporary Hesabgar Issue #17 exercised the actual cross-repository reusable workflow. Run [`45677327585`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45677327585) validated task `live-intake-smoke-20261125` and uploaded artifact `agent-task-17` (986 bytes, artifact ID `15052647029`, SHA-256 `684fcf539601637432ee08e861dc929ed989757ab1a47ddbab1cbe9f78471481`). The registered-project result is `validated-awaiting-activation` and not implementation-eligible; the workflow log explicitly confirms no lease was claimed and no model or implementation agent was invoked.
- The first attempt's two runs on `opened` and `labeled` failed closed because the test payload had an incorrect manifest digest. The canonical SHA-256 binding was corrected; the workflow accepted the task only after exact manifest/repository binding validation.
- Central PR #132 merged as `eb2ade7c18e5af3bafc67f7ee73613465d110e6d`, improving mismatch diagnostics and adding a regression fixture for the exact Hesabgar payload. Central PR #134 merged as `cd6c0f2f70927f67d11bdf00c3a84fcf187d4bab`, removing the duplicate `opened` trigger from the central first-party workflow.
- Target PR #18 merged as `530daceeaea180c9d2e4a3d333e3981a3dddbaad`, changed the target intake trigger to `labeled` and `edited`, and added its workflow path to the project-validation filters. Exact-head PR validation run [`45678323306`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45678323306) succeeded.
- A second live test of Issue #17 after PR #18 produced exactly one intake run [`45678817592`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45678817592), succeeded, and uploaded artifact `agent-task-17` (1,005 bytes, SHA-256 `99734bab30303c3b3c1c9a19c3481a9bd18d180228baddc0111f19196ac524c4`, artifact ID `15053470675`). The temporary Issue was closed again.
- Post-PR #18 Project Validation run [`45678762925`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45678762925) succeeded on main. Post-PR #18 APK/AAB build run [`45678762986`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45678762986) completed successfully. APK: 31,256,262 bytes, SHA-256 `a674589e10a9c1f740a0c73ab605f6a45f2adb6fa57a288bea37406211c2a5af`; AAB: 64,207,679 bytes, SHA-256 `fcba275bdb9d53f01e60c540996bb7951c189d4c09a523e259caf283b00c8859`. Both artifacts are unexpired CI artifacts, not published Releases.
- Central PR #138 merged the durable idempotent inbox importer. Central PR #141 merged the transport workflow: it validates the dispatch, artifact, immutable repository identity, source run/SHA, and re-fetches the live Issue to confirm it remains open, labeled, and body-identical before persisting to the `task-inbox` branch. Central PR #142 merged as `a67ce545db259a94bc4ec243d4ec2858dbb80455`; it serializes by repository ID + Issue number and retries concurrent inbox-branch pushes. Target PR #22 merged as `4195c58176bab1d0eab2d614d0125913c5e30f09`; it passes `secrets: inherit` and pins the reusable workflow to the reviewed central commit. Exact-head PR validation [`45685677330`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45685677330) and post-merge main validation [`45686596443`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45686596443) succeeded. A new live retest on the pinned reusable workflow succeeded at run [`45687022313`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45687022313), uploading artifact `agent-task-17` (1,005 bytes, SHA-256 `a59c8a2eb941a112255666e1b8b7c3582a82bc764688088eec372f46dd22d0e2`, artifact ID `15056447830`). The optional central dispatch step was skipped and the expected warning emitted because `JET_AI_CENTRAL_DISPATCH_TOKEN` is not configured; no central queue record was created. Temporary Issue #17 was closed again. The first attempt after PR #27 exposed that `github.workflow_sha` resolved to the caller repository SHA and failed closed before intake; central PR #144 replaced it with the explicit immutable central tooling SHA, and target PR #28 pinned to the corrected workflow. The final live retest [`45689900709`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45689900709) succeeded, including trusted central checkout, and uploaded artifact `agent-task-17` (1,005 bytes, SHA-256 `69ed63eac70223e14cea671aa4171d2766e3df063234a8ce859022cf321d1634`, artifact ID `15058605893`). The dispatch step was again skipped because the token is absent. The post-PR #28 main validation [`45689865694`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45689865694) and APK/AAB build [`45689865817`](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/45689865817) are still running. APK: 31,256,270 bytes, SHA-256 `fff124b700a5ebb2a8b5bb45f41b6fa79e837f6bf0a88a556bea9d6983e32b27`; AAB: 64,207,679 bytes, SHA-256 `ea82e2b2326209acba619ec71212b6801abd15b10ffeade919ef5cac8620a42e`. Both are unexpired CI artifacts, not Releases. Automatic dispatch requires two separate least-privilege Actions secrets; do not reuse one token across central and target trust boundaries. The project remains `registered`, `source_index.strategy=none`, app version `1.0.9+10`; no lease, model call, implementation dispatch, app source change, or release occurred.


## Latest verified checkpoint — 2026-12-04 (supersedes older intake/credential statements above)

- Current `main`: `5d19a5a234df0aee2208e333b604e5bfc7e79443`; current application-source baseline: `b140ddc4e9117ab47efd358cda330fe100e85192`.
- App version: `1.0.12+13`. Flutter validation and build workflow pin: `3.50.1`.
- Central project binding: project ID `hesabgar-man`, repository ID `1423683236`, manifest SHA-256 `61b32465f7c0c8d5eff28523bda66c217c2ef481936cc6188ab2820d8b91306e`, lifecycle `registered`.
- The main-branch caller workflow now checks out the pinned central control plane using the target-side repository credential `JET_AI_CONTROL_PLANE_WRITE_TOKEN`, validates the trusted GitHub Issue, and writes the canonical record to the central `task-inbox`. This is the current transport; the older two-token dispatch design described in historical log entries is superseded for this path.
- Temporary Hesabgar Issue #49 initial ingestion run [47350333241](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47350333241) succeeded; identical replay [47350419883](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47350419883) succeeded and returned `already_ingested` without a second commit. Canonical record: `.agent/inbox/1423683236/49.json`; `queue_status=awaiting_activation`.
- The central record confirms `lease_claimed=false`, `agent_dispatched=false`, `model_called=false`, `source_uploaded=false`, and `implementation_eligible=false`.
- Remaining integration gap: Hesabgar has no project-bound lease/session adapter or caller path to central `task_session` / `session_state_persistence`. The central lease contract now accepts `chatgpt`, `grok`, and `human`; JET VPN canonical lease handoff is implemented and verified. Build the equivalent Hesabgar adapter in a separate reviewed PR.
- Keep lifecycle `registered`, `source_index.strategy=none`, version `1.0.12+13`, signing and release workflows unchanged. Manual Android device acceptance remains outstanding.


## Latest adapter/transport checkpoint — 2026-12-04

- Current `main`: `ac17572a10d0ffb2ddca7774fda75dffabace693`. Application source remains unchanged at `b140ddc4e9117ab47efd358cda330fe100e85192`; app version remains `1.0.12+13`; Flutter toolchain remains `3.50.1`.
- Hesabgar PR [#51](https://github.com/majidbusy09-blip/hesabgar_man/pull/51) added the project-bound contract adapter and 14 tests; merged as `2390967302055b87d06efd8244294f7017926905`.
- Control-plane PR [#35](https://github.com/majidbusy09-blip/project-control-plane/pull/35) aligned shared transport with ChatGPT/Grok/human ownership and schema-3 `record`; merged as `4cf3ba21d171b1efb0146011f6bb11aaf29d2704`. Exact-head and post-merge control-plane validation each passed all 300 tests (runs `47417017013` and `47417104339`).
- Hesabgar PR [#52](https://github.com/majidbusy09-blip/hesabgar_man/pull/52) added a guarded wrapper from the project adapter to the shared transport; merged as `d609bc63b1ec588df6e6fd08fc4545f6760540d3`. Exact-head run `47417338410` passed 18 adapter tests; post-merge run `47417404855` passed.
- Hesabgar PR [#53](https://github.com/majidbusy09-blip/hesabgar_man/pull/53) added a real local bare-Git-remote integration fixture through the adapter and shared transport; merged as `ac17572a10d0ffb2ddca7774fda75dffabace693`. Exact-head run [47417699855](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47417699855) passed all 19 tests. Post-merge adapter run [47417755748](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47417755748) passed.
- The local bare-remote fixture verified a project-isolated Hesabgar lock ref and record path, Grok owner, pinned base SHA, immutable project binding, remote commit, and original `claimed_at`. It did not contact GitHub or claim a real lease.
- **Remaining integration gap:** no Hesabgar issue-comment lease workflow yet; no connected central `task_session` or `session_state_persistence` caller workflow; no end-to-end inbox-to-PR acceptance. The adapter refuses all lease operations while the trusted manifest lifecycle is `registered`.
- Build workflow run `47416505505` was cancelled during later pushes; no app source was changed by these tooling PRs. Subsequent APK/AAB build run `47417755751` was pending at the time of this checkpoint; do not treat it as a passed build.
- Keep lifecycle `registered`, `source_index.strategy=none`, app version, signing, and release workflow unchanged. No real lease, model call, source execution, patch application, release, or deployment occurred.


## Latest durable session workflow checkpoint — 2026-12-04

- Current Hesabgar main: `d4aeccf8a84c5cb6f2505d61002db28a489bd441`. Application-source baseline remains `b140ddc4e9117ab47efd358cda330fe100e85192`; app version `1.0.12+13`; Flutter `3.50.1`.
- Central PR [#37](https://github.com/majidbusy09-blip/project-control-plane/pull/37) merged Grok-owned project-task support and correct GitHub Actions audit attribution. Exact-head run `47420001056` passed 301 tests.
- Central PR [#38](https://github.com/majidbusy09-blip/project-control-plane/pull/38) merged safe ephemeral-workspace recovery: a missing task branch on a fresh runner is recreated from the exact lease base; an existing dirty or advanced branch remains fail-closed. Exact-head run `47420466936` passed 302 tests; post-merge validation run `47420554402` passed.
- Hesabgar PR [#57](https://github.com/majidbusy09-blip/hesabgar_man/pull/57) merged the Issue-comment lease workflow and central session delivery path as `40608ea58d69b2637fa089804a042aeef6d9f404`.
- Hesabgar PR [#60](https://github.com/majidbusy09-blip/hesabgar_man/pull/60) merged registry freshness checks, safe recovery-bundle creation for a refused fast-forward push, and accurate commit/push reporting as `b85d8f4ffe02ee5d0cb4df5ae86a2870fffbc87e`. Exact-head run [47421609198](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47421609198) passed all 31 tests; post-merge adapter run `47421691840` passed.
- Hesabgar PR [#61](https://github.com/majidbusy09-blip/hesabgar_man/pull/61) added the stale central-registry rejection regression test and merged as `d4aeccf8a84c5cb6f2505d61002db28a489bd441`. Exact-head run [47421863547](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47421863547) passed all 31 tests.
- The Issue-comment workflow now validates trusted author/Issue/label, uses a per-Issue concurrency lock, checks the project lifecycle, and creates schema-3 handoff provenance. On an active project it is wired to central `task_session` and `session_state_persistence`: exact leased base, bounded source-path selection from allow/exclude patterns, task-inbox session/audit persistence, human-operated context artifact, and a recovery bundle if the central fast-forward push is refused.
- The workflow checks that the writable `task-inbox` checkout's schema and full manifest digest set match the separately pinned central-code checkout. The task-inbox branch is behind central main, but its current schema and manifest digests match; future drift blocks session preparation until the state branch is synchronized.
- **Lifecycle boundary:** central Hesabgar manifest remains `registered`. Therefore the live Issue workflow returns `blocked` before transport; no real lease, workspace, or session has been created. Active-path behavior is fixture-tested only. No model API/call, source execution, patch application, release, or deployment occurred.
- The latest APK/AAB build workflow run [47421942676](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47421942676) was in progress at this checkpoint; no build success is claimed.


## Android build runner note — 2026-12-04
- Main after docs reconciliation PR #62 is `d4aeccf8a84c5cb6f2505d61002db28a489bd441`; app source remains unchanged at `b140ddc4e9117ab47efd358cda330fe100e85192`.
- Build run [47422206105](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47422206105) failed while preparing Android NDK `28.2.13676358`: SDK Manager reported an unreadable ZIP/SeekableByteChannel error during download/unzip. This is a runner SDK package acquisition failure, not an application compile diagnostic. The failed job was re-queued for retry; do not mark build validation passed until the retry completes.


## Pre-lease inbox and registry guard — 2026-12-04
- Hesabgar PR [#66](https://github.com/majidbusy09-blip/hesabgar_man/pull/66) merged as `6fdeeac995094a2c53c868b76ee6ef96be8d9df4`.
- The Issue-comment lease command now validates the central `task-inbox` checkout's schema and complete manifest digest set against pinned central code **before** any lease mutation. It also requires the exact canonical inbox record to match repository/project/manifest/task/Issue identity, `implementation_eligible=true`, and an eligible queue/session state.
- These checks occur before the shared GitHub-ref transport, preventing a missing, stale, cross-project, or ineligible inbox record from leaving an orphaned real lease. Exact-head adapter run [47424170340](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47424170340) passed all 33 tests.
- Current Hesabgar main: `6fdeeac995094a2c53c868b76ee6ef96be8d9df4`; application source remains `b140ddc4e9117ab47efd358cda330fe100e85192`; version `1.0.12+13`; Flutter `3.50.1`.
- Latest APK/AAB workflow run [47424246306](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47424246306) is pending. Earlier run [47422206105](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47422206105) hit an Android NDK ZIP acquisition/unzip error; do not mark build validation passed until the latest run completes.
- Lifecycle remains `registered`; no real lease or active session was created. No model call, source execution, patch application, release, or deployment occurred.


## Android build verification — 2026-12-05
- Build run [47424408194](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47424408194) on main SHA `7a0eebb77836ce933423dbae8a3750181cd558c4` completed successfully.
- Both non-expired workflow artifacts are present: `hesabgar-apk` (31,278,232 bytes) and `hesabgar-aab` (64,262,077 bytes).
- The build job conclusion is `success`; the separate manual-approval GitHub Release job was `skipped`. This verifies artifact production, not publication or device-level acceptance.
- App version remains `1.0.12+13`; application source baseline remains `b140ddc4e9117ab47efd358cda330fe100e85192`.
- The earlier NDK archive acquisition failure was transient and the subsequent main build completed successfully.
- Remaining readiness evidence: authorized review of branch protection/rulesets, least-privilege verification of the central write credential, and separately approved controlled active-path smoke test. Lifecycle remains `registered`; no real lease was claimed.


## Central preflight fixture coverage — 2026-12-05
- Hesabgar PR [#69](https://github.com/majidbusy09-blip/hesabgar_man/pull/69) merged as `9868863a58da0c74855e087e3e8fe9b8eafb0112`.
- Added local temporary-Git fixtures exercising the actual pre-lease validators rather than mocking the validation helpers. Coverage includes valid eligible inbox records, non-eligible records, cross-repository records, wrong branch, matching central schema/manifest snapshots, and schema drift.
- Exact-head adapter run [47467300846](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47467300846) passed all 39 tests.
- Current main: `9868863a58da0c74855e087e3e8fe9b8eafb0112`; app source remains `b140ddc4e9117ab47efd358cda330fe100e85192`; version `1.0.12+13`.
- Build run [47424408194](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47424408194) previously produced both APK/AAB artifacts successfully; this test-only change does not modify app source. A newer main workflow is running after the documentation/test updates.
- No active lifecycle, real lease, model call, source execution, release, or deployment occurred.


## Owner-confirmed Android acceptance — 2026-12-05
- Owner confirmation: installation and application operation are accepted.
- Latest main build run [47467412750](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47467412750) completed successfully; build job passed and the manual-approval GitHub Release job was skipped.
- Current main at this checkpoint: `1514bd1bba6bd658332f3c3fb873b796123793fd`; application source remains `b140ddc4e9117ab47efd358cda330fe100e85192`; version `1.0.12+13`; Flutter `3.50.1`.
- The owner did not provide device model, Android version, build identifier installed, or a feature-by-feature test report; none is inferred here.
- This closes manual installation/operation acceptance only. It does not publish a release or authorize lifecycle activation, a real lease, patch application, or deployment.
- Next technical gate remains the local-only full session-delivery/task-session/persistence integration harness. Prior unmerged test attempts (#63/#64) must be inspected and corrected; the available full-integration branch test still patches the central task-session and persistence functions, so it is not true end-to-end integration evidence.


## Full local session-delivery integration — 2026-12-05
- Hesabgar PR [#72](https://github.com/majidbusy09-blip/hesabgar_man/pull/72) merged as `d8b709246430be92cec8905d517f8236f0ecd22b`; this adds two real local integration tests and changes no application source.
- Exact-head adapter run [47468887871](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47468887871) passed all 41 tests. The new tests call the actual `prepare_and_persist_session`, central `prepare_human_task_session`, and central `persist_task_session_state` functions.
- Success-path evidence: temporary project/state repositories, local bare remote, canonical inbox status `in_progress`, immutable handoff/audit records, direct-child persistence commit, fast-forward-only push, and unchanged project source HEAD.
- Concurrency-failure evidence: an independent local writer advances the bare remote; actual persistence rejects the non-fast-forward update, and the caller creates a verified recovery bundle. No force-push or rebase is performed.
- No GitHub API calls, live lease, lifecycle activation, model invocation, source execution, patch application, release, or deployment occurred.
- Current main: `d8b709246430be92cec8905d517f8236f0ecd22b`; application source remains `b140ddc4e9117ab47efd358cda330fe100e85192`; version `1.0.12+13`; Flutter `3.50.1`.
- Latest Android build run [47467412750](https://github.com/majidbusy09-blip/hesabgar_man/actions/runs/47467412750) passed; retained artifacts: APK 31,278,226 bytes and AAB 64,262,077 bytes. Manual Release job skipped. Owner installation/operation acceptance was confirmed separately.
- Remaining activation gates are external branch-protection/ruleset attestation, least-privilege credential verification, and separate approval for a controlled active-path smoke test. Lifecycle remains `registered`.


## Read-only activation-boundary recheck — 2026-12-05
- Current Hesabgar main: `84ffbf78bc456ac56605ad7d0552980c1f7f6557`; control-plane main: `cbd9fcd3f94135b5b64c4a044017fbc9ef324734`.
- Compared the complete current schema, global registry, and both project manifests between control-plane `main` and `task-inbox`. All four tracked inputs are byte-identical (same Git blob SHAs): schema `9a21d197764564989f88fdc9c2c204c5a97752db`; Hesabgar manifest `06ea4ac0ade65456da46cdd5c8f56240cc9c754a`; JET VPN manifest `e09fa16a2435907dc5c21257e5fdeaa97b655bb3`; registry `825f1a93ad932e327b6c2356d01628ba5989ac29`.
- Both central project lifecycles remain `registered`. Hesabgar Issue #49 inbox record remains `awaiting_activation`, `implementation_eligible=false`, with all execution flags false and no session. No Hesabgar lease-lock branch was found.
- Caller token boundaries were inspected: the repository-scoped `GITHUB_TOKEN` is used by the shared lease transport to write the lease ref in the Hesabgar repository; `JET_AI_CONTROL_PLANE_WRITE_TOKEN` is used for pinned central-code and writable `task-inbox` checkouts. Workflow permissions are `contents: write` and `issues: write`, matching lease-ref and Issue-comment actions. This confirms wiring intent, not the actual PAT's configured scope.
- Branch-protection/ruleset settings remain unverified because the connected GitHub integration receives HTTP 403 for those settings. Secret values/metadata are not readable, so the presence and least-privilege scope of `JET_AI_CONTROL_PLANE_WRITE_TOKEN` cannot be independently attested.
- No lifecycle change, real lease, active session, model invocation, source execution, patch application, release, or deployment occurred.
- Next: obtain an authorized maintainer's branch-protection/ruleset attestation and verify the central credential is restricted to the required central repository permissions. Only after those checks may the owner separately approve one controlled active-path smoke test.
