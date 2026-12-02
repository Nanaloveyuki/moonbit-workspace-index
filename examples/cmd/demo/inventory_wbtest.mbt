///|
async test "package inventory replays source membership and reassigns on manifest edits" {
  let directory = @fs.tmpdir(prefix="workspace-index-inventory-")
  defer @fs.remove(directory, recursive=true)
  let root = "\{directory}/workspace"
  let state = "\{directory}/index"
  let output = "\{directory}/inventory"
  let checkpoint = "\{output}/inventory.json"
  seed(root)
  @fs.mkdir("\{root}/app/sub")
  @fs.write_text("\{root}/app/sub/keep.mbt", "pub fn keep() -> Int { 1 }\n")
  let index = @index.Index::open(root, state_dir=state)
  defer index.close()
  assert_eq(@packages.sync(state, output), ["app", "shared"])

  @fs.rename("\{root}/app/main.mbt", "\{root}/shared/copy.mbt")
  ignore(index.reconcile())
  assert_eq(@packages.sync(state, output), ["app", "shared"])
  let after_move = @json.parse(@fs.read_text(checkpoint))
  assert_true(
    after_move
    is {
      "packages": {
        "app": ["app/sub/keep.mbt"],
        "shared": ["shared/copy.mbt", "shared/util.mbt"],
        ..
      },
      ..
    },
    msg=after_move.stringify(),
  )

  @fs.write_text("\{root}/app/sub/moon.pkg", "")
  ignore(index.reconcile())
  assert_eq(@packages.sync(state, output), ["app", "app/sub"])
  let after_manifest = @json.parse(@fs.read_text(checkpoint))
  guard after_manifest
    is { "cursor": String(previous), "packages": packages, .. } else {
    fail("expected package checkpoint")
  }
  assert_true(
    packages
    is {
      "app": [],
      "app/sub": ["app/sub/keep.mbt"],
      "shared": ["shared/copy.mbt", "shared/util.mbt"],
      ..
    },
  )
  @fs.write_text("\{root}/app/sub/keep.mbt", "pub fn keep() -> Int { 2 }\n")
  @fs.remove("\{root}/docs/guide/start.md")
  let update = index.reconcile()
  assert_eq(@packages.sync(state, output), [])
  let after_contents = @json.parse(@fs.read_text(checkpoint))
  assert_true(
    after_contents
    is { "cursor": String(current), "packages": current_packages, .. } &&
    current == update.cursor.encode() &&
    current != previous &&
    current_packages == packages,
  )
}
