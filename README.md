# MoonBit workspace index

This native MoonBit library maintains a resumable inventory of regular files under one workspace root. A commit publishes the file records and their change batch together. Independent consumers share the committed index and save their own cursors.

## Writer and consumers

Import `Nanaloveyuki/moonbit-workspace-index` as `@index`. Open one writer with `@index.Index::open(workspace, state_dir=state)`. Keep the dedicated state directory outside the workspace. Opening installs the standard library watcher and reconciles files changed while the writer was away. The writer calls `poll()` to process the next watcher batch or periodic reconciliation deadline. `reconcile()` requests a full sweep immediately. Close the writer when finished.

A consumer opens `@index.open_reader(state)` and reads `reader.snapshot()` to obtain the file list and its matching cursor. Once the consumer finishes processing the snapshot, it saves `snapshot.cursor.encode()`. On the next run, it opens a fresh reader and calls `reader.changes_since(@index.Cursor::decode(saved))`. Apply batches in order and save the cursor of the last successfully processed batch. If the result is `ResnapshotRequired`, process a fresh snapshot. A reader continues to see the commit it opened until it is reopened.

See the [shared demo and standalone consumers](examples/README.md) for a package inventory and an incremental Markdown renderer. The demo prints scan and rebuild scope for single-file updates.

## Behavior

- `retain_batches` defaults to 128. Zero disables replay across commits. `rebuild=true` creates a new cursor generation and invalidates earlier cursors. An ordinary restart keeps the generation and retained batches.
- Watcher notifications mark paths to check. File records describe observed state, so multiple filesystem operations can become one net change. Unambiguous watcher rename hints can produce `Renamed`. Other moves appear as additions and removals. `reconcile_interval_ms` defaults to 30,000 and bounds when a polling writer checks for missed notifications.
- Paths preserve their on-disk spelling and join components with `/`. The scanner indexes hidden regular files and skips symlinks, Windows reparse points and special files. The top-level `.git` and `_build` trees are excluded. Linux can index a filename containing a literal backslash.
- File records contain size, timestamps and a content fingerprint. Incremental scans list affected parent directories and read changed files or subtrees. `Update.scanned_files` and `Update.scanned_directories` report that work. Full reconciliation reads all indexed files.
- The state is one JSON document replaced atomically from a synced temporary file in the same directory. A local filesystem and one writer per state directory are required. Each commit serializes the snapshot and retained history. Recovery covers process termination. The filesystem determines durability across machine power loss.

## Verification

Use MoonBit `0.1.20261126` or a newer compatible toolchain with native C compilation. The bundled Windows runtime requires MSVC and the Windows SDK. Run the same commands from the Linux filesystem in WSL and from an NTFS checkout using Windows MoonBit.

```sh
moon check --target native
moon test --target native
moon run acceptance --target native
moon run examples/cmd/demo --target native
```

The acceptance program checks live notifications, batch renames, cross-directory moves, atomic replacement, Unicode and case-only renames. It forcibly stops an index writer, leaves a partial pending file, and checks the reopened index and cursor results against an independent recursive scan. The test suite also runs seeded replay and filesystem traces with reduced counterexamples.

The suite, acceptance program and consumer demo have passed on WSL2 with ext4 and on native Windows with NTFS, MSVC 14.44 and Windows SDK 10.0.26100 using MoonBit `0.1.20261126`. The [native CI workflow](.github/workflows/native.yml) runs the same commands on GitHub's Linux and Windows runners.

Project agent skills document [replay checks](.agents/skills/workspace-index-replay-checks/SKILL.md) and [native acceptance](.agents/skills/workspace-index-native-acceptance/SKILL.md).
