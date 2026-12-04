# Hesabgar JET AI lease adapter

This package is a project-specific boundary around the shared control-plane
lease and schema-3 handoff contracts.

## Current scope

- Resolves Hesabgar only through the checked-out trusted central registry.
- Pins immutable repository identity `1423683236`, project ID
  `hesabgar-man`, default branch `main`, manifest schema 1, and the current
  manifest digest.
- Derives lease refs and record paths under a Hesabgar-only namespace.
- Preserves and validates the complete canonical schema-2 lease record,
  including its original `claimed_at`, when constructing schema-3 handoffs.
- Rejects summary/record mismatches, expired leases, missing canonical fields,
  stale manifest bindings, and cross-project records.
- Exposes a guarded operation wrapper for the shared GitHub-ref transport.
- Refuses all real lease operations while the central manifest lifecycle is
  `registered`; after activation, the wrapper passes only the fixed Hesabgar
  repository identity and exact project binding to the shared transport.

## Deliberate non-capabilities

This first adapter slice does not contact GitHub, create/renew/release a lock
ref, prepare a workspace, persist a session, invoke a model, execute app code,
apply patches, or create a PR. The remote CAS transport and caller workflow
integration remain separate gates. The test workflow uses only synthetic
fixtures and the pinned central contract package.

Run locally after checking out the same central control-plane revision:

```bash
PYTHONPATH=.jet-ai/central/src:. python -m unittest discover \
  -s tools/hesabgar_jet_ai/tests -p "test_*.py" -v
```
