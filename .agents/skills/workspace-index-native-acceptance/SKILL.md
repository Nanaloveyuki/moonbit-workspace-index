---
name: workspace-index-native-acceptance
description: Run and diagnose native workspace-index scans, watcher updates, and forced-restart tests on WSL Linux and Windows NTFS.
---

# Workspace index native acceptance

Use this workflow for changes to `scan.mbt`, watcher use in `index.mbt`, atomic storage, or the acceptance program. Run Linux validation from the WSL filesystem. Run Windows validation using Windows `moon.exe`, MSVC or `clang-cl`, and a Windows checkout and temporary directory on NTFS. Record `moon version`, the operating system, the filesystem, and the exact failing command.

```sh
moon check --target native
moon test --target native
moon run acceptance --target native
moon run examples/cmd/demo --target native
```

## Localize a failure

- Run `moon test scan_trace_wbtest.mbt --target native` for the generated filesystem trace. The test supplies watcher events explicitly and compares each incremental result to a separate recursive read of actual files. Record the seed, the failing step, and the reduced trace. A failure here points to scan scope, path handling, or file observation.
- Run the acceptance program for live notification behavior. Its live-phase deadline expires before periodic reconciliation, so a pass demonstrates watcher-driven convergence. Compare files and their records after convergence. Several filesystem operations can collapse into one net batch.
- For startup or shutdown ordering, run `moon test index_wbtest.mbt --target native`. The tests cover writes during a sweep, closing an idle poll, a failed commit, and fallback after watcher loss.
- The restart scenario waits for a child writer's ready signal, leaves a truncated `index.pending`, and forcibly stops the child. Check that the old committed snapshot remains readable and that reopening replays the offline changes. Keep state, readiness markers, and example output outside the watched root.
- On a staged Windows checkout, check the compiler diagnostic before changing repository code. The bundled Windows runtime needs an MSVC-compatible compiler and SDK. Keep case-only names and Linux literal backslashes as separate platform-specific scenarios.
