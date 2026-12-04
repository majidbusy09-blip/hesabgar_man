# حسابگر من — Project Context

## Product
«حسابگر من» یک اپلیکیشن اندرویدی فارسی‌زبان برای ماشین‌حساب روزمره، علمی و حسابداری و مجموعه‌ای از ابزارهای مالی و شخصی است. تجربه محصول فارسی و راست‌به‌چپ است و فونت Vazirmatn در رابط استفاده می‌شود.

## Verified repository baseline
- Repository: `majidbusy09-blip/hesabgar_man`
- Immutable GitHub repository ID: `1423683236`
- Default branch: `main`
- Current verified main baseline: `d4aeccf8a84c5cb6f2505d61002db28a489bd441` (latest session workflow/test integration commit)
- Application-source baseline: `b140ddc4e9117ab47efd358cda330fe100e85192` (unchanged by later JET AI tooling commits)
- `pubspec.yaml` version: `1.0.12+13` (preserved; do not bump without explicit owner request)
- Package name: `hesabgar_man`
- Dart SDK constraint: `>=3.0.0 <4.0.0`
- CI Flutter toolchain: `3.50.1`
- Primary source directory: `lib/`
- Automated tests: `test/`

## Application entry and module boundaries
- `lib/main.dart`: Flutter entry point, localization setup, providers, app theme and main scaffold; it initializes notification handling.
- `lib/core.dart`: shared application state, theme/feedback providers and common utilities.
- `lib/features.dart`: calculator, finance, calendar, expenses and settings feature logic/UI. This is currently a large shared module; prefer incremental extraction only when separately scoped.
- `lib/calendar_v2.dart`: calendar implementation.
- `lib/checks.dart`: check-management models and UI.
- `lib/notifications.dart`: local notification setup and routing.
- `assets/brand/`, `assets/fonts/`, `assets/sounds/`, and `assets/banks/`: bundled visual, typography, sound and bank assets.

## Product capabilities documented in the repository
- Basic, scientific and accounting calculator modes; arithmetic history, memory, DEG/RAD angle mode and live result preview.
- Persian (Jalali), Gregorian and Hijri calendar views and date conversion.
- Expense recording with Persian dates.
- Deposit-interest calculation, gold-price lookup and unit conversion.
- Theme customization, including photo-derived theme colors; sound and haptic feedback controls.
- Check-management and local notification modules are present in the source tree.

## Data and network boundaries
- The README states that expense data and settings are stored locally on the device.
- Gold-price retrieval is the documented online data flow.
- Do not broaden network transmission of personal financial data without an explicit privacy review and owner approval.
- Signing configuration and secrets must remain outside source control.

## CI, source indexing and release boundaries
- `.github/workflows/project-validation.yml` pins Flutter 3.27.4 and runs dependency resolution, static analysis, and tests.
- The workflow checks out central JET AI semantic tooling at a fixed reviewed commit, verifies the live immutable repository ID and exact source SHA, and generates a project-bound resolved index and curated critical-path report in the CI workspace.
- The central context selector and impact analyzer have passed an actual-data smoke test against the Hesabgar index, including Git blob verification for `lib/main.dart`.
- These generated indexes are CI artifacts, not committed application files; central manifest lifecycle remains `registered` and `source_index.strategy=none`.
- `.github/workflows/build.yml` may build APK/AAB artifacts on ordinary pushes, but GitHub Release publication is separated into a manual `workflow_dispatch` job that requires explicit `publish_release=true` on `main`.
- The pre-documentation baseline `8f84499f68aab7a886da4326a353e104f77e705b` passed Project Validation run `45609756813` (run #31) and build run `45609756943` (run #343). The current `main` HEAD `cbb94ce66e543b41e82c6e34f35a0875b99a8d77`, including documentation PR #8, was then validated by Project Validation run `45617630092` (run #36) and build run `45617630206` (run #344); both succeeded. No GitHub Release was published.
- The generated lockfile remains a CI artifact for review; it is not yet committed to `main` (latest artifact ID `15020045844`, SHA-256 `5e758df74d809f0b11c56f834364456d16d7d1bf48534312bc08dd84fa542cac`).

## Architecture and maintenance
- Keep calculator/finance business logic testable independently of widgets.
- Preserve existing data formats and local storage compatibility unless a migration is explicitly designed and tested.
- Keep notification scheduling, notification payload routing and check identifiers deterministic.
- Avoid changing unrelated screens or feature behavior while fixing a localized defect.


## Live repository reconciliation — 2026-12-04
- Current `main`: `5d19a5a234df0aee2208e333b604e5bfc7e79443`.
- Current application-source baseline: `b140ddc4e9117ab47efd358cda330fe100e85192`; later commits through current main change task-intake workflow/configuration and project documentation, not application source.
- Current app version: `1.0.12+13`; do not bump without an explicit product request.
- Current Flutter validation/build toolchain on `main`: `3.50.1`.
- Central JET AI manifest: project `hesabgar-man`, repository ID `1423683236`, lifecycle `registered`, `source_index.strategy=none`, manifest digest `61b32465f7c0c8d5eff28523bda66c217c2ef481936cc6188ab2820d8b91306e`.
- Data-only central intake for temporary Issue #49 succeeded in run `47350333241`; identical replay succeeded in run `47350419883` and returned `already_ingested` without another inbox commit. Central record: `.agent/inbox/1423683236/49.json`, queue status `awaiting_activation`.
- Intake proves trusted identity binding and durable data-only persistence only. It does not authorize project activation, lease acquisition, model invocation, source execution, patch application, or release.


## JET AI lease integration checkpoint — 2026-12-04
- Hesabgar project-bound lease adapter is implemented in `tools/hesabgar_jet_ai/lease_adapter.py`; it resolves the trusted central manifest and pins project ID `hesabgar-man`, repository ID `1423683236`, and manifest digest `61b32465f7c0c8d5eff28523bda66c217c2ef481936cc6188ab2820d8b91306e`.
- It delegates to the shared central GitHub-ref lease transport only after the lifecycle gate, validates canonical lease results, and preserves the exact `claimed_at` record.
- Contract tests include a local bare Git remote integration; no live GitHub lock ref or real lease is created by tests.
- Central issue-comment workflow and central `task_session` / `session_state_persistence` integration are still pending. Keep lifecycle `registered`; no real lease is permitted yet.


## Human-operated task-session delivery — 2026-12-04
- The Issue-comment workflow is implemented at `.github/workflows/hesabgar-agent-lease-commands.yml`. It accepts only trusted owner/member/collaborator comments on open `agent-task` Issues and serializes lease operations per Issue.
- It checks out the Hesabgar project, pinned central code, and writable central `task-inbox` state as separate sibling trees. The central code pin is `faeda110c64b5edbc8b4b8ecd74750b851829b0e`.
- While lifecycle is `registered`, the lease command returns a blocked result before calling transport. No real lease has been claimed.
- For a future active lifecycle, the workflow adds Issue body SHA-256, Issue URL/number, workflow run ID/attempt, and deterministic handoff ID; prepares a bounded source context from the exact lease base and task allow/exclude patterns; calls central `task_session`; and persists only the canonical inbox/handoff/audit delta with central `session_state_persistence` using fast-forward-only push.
- The state checkout's schema and full manifest digest set must match the pinned central-code checkout. Stale state snapshots fail closed. If a local state commit is created but its push is refused, a verified Git bundle is uploaded for manual recovery.
- The workflow does not call ChatGPT/Grok APIs, execute application source, apply patches, merge PRs, release, or deploy. Human-operated ChatGPT/Grok work remains separate from GitHub task/session preparation.
- The project remains `registered` pending a separate readiness/activation approval. App source baseline `b140ddc4e9117ab47efd358cda330fe100e85192`; version `1.0.12+13`; Flutter `3.50.1`.


## Main SHA correction — 2026-12-04
The docs-only PR #62 itself advanced Hesabgar main to `d4aeccf8a84c5cb6f2505d61002db28a489bd441`. Application-source baseline remains `b140ddc4e9117ab47efd358cda330fe100e85192`; app version remains `1.0.12+13`.
