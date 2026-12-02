---
name: workspace-index-replay-checks
description: Validate cursor, retention, and rename changes in moonbit-workspace-index using its independent replay model and focused regression tests.
---

# Workspace index replay checks

Read `model.mbt`, `model_trace_wbtest.mbt`, and `model_rename_wbtest.mbt` for changes to batch construction or cursor semantics. Read `storage.mbt` and `storage_wbtest.mbt` when a change also affects persisted states. The public interface is generated in `pkg.generated.mbti`.

## Model the observable contract

- A snapshot and its cursor describe one committed revision. Replay starts strictly after the supplied cursor and ends at the reader's revision.
- Replay is available at the boundary immediately before the oldest retained batch. Earlier cursors, future cursors, and cursors from another generation require a fresh snapshot.
- An unchanged scan leaves the revision unchanged. A retention change can shrink the replay window at that same revision. Zero retention still allows empty replay at the current cursor.
- A rename replaces one old path with one new record. Conflicting or chained hints can leave the file identity ambiguous. The replay still needs to reach the exact snapshot when such hints fall back to additions and removals.
- A reader pins the revision it opened. Consumers with persistent checkpoints open the reader after acquiring their own checkpoint lock and advance the checkpoint after applying the published work.

## Extend a property

Keep an independent ledger of logical revisions and retained entries. Generate bounded traces with repeated paths, no-op updates, retention changes, generation resets, and clients at different revisions. Compare the snapshot and each requested replay after every step. Apply returned batches to the client's saved file map and compare exact records at the endpoint.

Use `moonbitlang/core/quickcheck` from the white-box import in `moon.pkg`. Preserve the seed and the minimized trace in a failure report. Keep commands valid under shrinking, using operations with defined outcomes for absent or duplicate paths. Add a fixed regression when the minimized trace exposes a production defect.

```sh
moon test model_trace_wbtest.mbt --target native
moon test model_rename_wbtest.mbt --target native
moon test storage_wbtest.mbt --target native
```

Regenerate the interface with `moon info --target native` when a public type or method changes.
