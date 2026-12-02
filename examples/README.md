# Workspace index consumers

The demo runs one writer and two independent consumers against a fixture with MoonBit packages and Markdown pages.

```sh
moon run examples/cmd/demo
```

The demo prints the scanned directories and rebuilt pages after one Markdown edit. It then creates a MoonBit source file, prints the changed package, and checks that the Markdown consumer has no work on that batch.

Pass a new directory to keep the fixture, committed index, and projections. The two consumers can then run as separate processes against the same index. Use dedicated output directories outside the workspace.

```sh
moon run examples/cmd/demo -- index-demo
moon run examples/cmd/packages -- index-demo/index index-demo/another-inventory
moon run examples/cmd/markdown -- index-demo/workspace index-demo/index index-demo/another-site
```

The package consumer writes `inventory.json` with the source paths of each package and its own cursor in one replacement. It discovers `moon.pkg` and `moon.pkg.json` from the indexed tree and assigns `.mbt` and `.mbt.md` files to their nearest package within a module. Source additions, removals, and moves update the affected package lists. Adding, removing, or moving a manifest recomputes file ownership. It takes the supplied root as the inventory scope.

The Markdown consumer writes individual HTML files under `pages/`. Its small renderer supports headings and plain text. It saves its cursor after publishing the affected pages. If a cursor has expired, the package consumer regenerates the inventory from the snapshot and the Markdown consumer reconciles all generated pages against the snapshot.
