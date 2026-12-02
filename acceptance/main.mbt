///|
async fn main {
  match @env.args() {
    [program] => {
      let program = @fs.realpath(program)
      let directory = @fs.tmpdir(prefix="workspace-index-acceptance-")
      defer @fs.remove(directory, recursive=true)
      let root = "\{directory}/workspace"
      let state = "\{directory}/index"
      seed(root)
      let (start, last) = verify_live_changes(root, state)
      verify_restart(program, directory, root, state, start, last)
      println("Workspace index acceptance passed")
    }
    [_, "--child", root, state, ready] => wait_to_be_killed(root, state, ready)
    _ => raise Failure("usage: moon run acceptance --target native")
  }
}

///|
async fn seed(root : String) -> Unit {
  for dir in ["src/split", "docs/deep", "untouched"] {
    @fs.mkdir("\{root}/\{dir}", recursive=true, allow_existing=true)
  }
  for
    file in [
      ("src/rename-a.mbt", "a"),
      ("src/rename-b.mbt", "b"),
      ("src/move.mbt", "move"),
      ("src/split/leaf.mbt", "nested"),
      ("docs/Case.md", "case"),
      ("docs/原稿.md", "标题\n正文"),
      ("docs/atomic.md", "before"),
      ("docs/deep/edit.md", "edit"),
      ("untouched/keep.txt", "keep"),
    ] {
    let (path, content) = file
    @fs.write_text("\{root}/\{path}", content)
  }
}

///|
async fn verify_live_changes(
  root : String,
  state : String,
) -> (@index.Snapshot, @index.Snapshot) {
  let writer = @index.Index::open(
    root,
    state_dir=state,
    reconcile_interval_ms=60000,
  )
  defer writer.close()
  let start = writer.snapshot()
  assert_eq(observe_files(start.files), read_tree(root))

  @fs.rename("\{root}/src/rename-a.mbt", "\{root}/src/renamed-a.mbt")
  @fs.rename("\{root}/src/rename-b.mbt", "\{root}/src/renamed-b.mbt")
  let (previous, _) = after_notifications(
    writer, root, state, start, "batch rename",
  )

  @fs.rename("\{root}/src/move.mbt", "\{root}/docs/deep/moved.mbt")
  let (previous, _) = after_notifications(
    writer, root, state, previous, "cross-directory move",
  )

  @fs.write_text("\{root}/docs/staged.tmp", "AFTER!")
  @fs.rename("\{root}/docs/staged.tmp", "\{root}/docs/atomic.md", replace=true)
  let (previous, _) = after_notifications(
    writer, root, state, previous, "atomic replacement",
  )

  @fs.rename("\{root}/docs/原稿.md", "\{root}/docs/改稿-한글.md")
  @fs.write_text("\{root}/docs/改稿-한글.md", "更新\n제목")
  let (previous, _) = after_notifications(
    writer, root, state, previous, "Unicode",
  )

  @fs.rename("\{root}/docs/Case.md", "\{root}/docs/case.md", replace=true)
  let (previous, _) = after_notifications(
    writer, root, state, previous, "case-only rename",
  )

  let previous = if @async.platform is Linux {
    @fs.write_text("\{root}/src/split\\leaf.mbt", "literal backslash")
    let (snapshot, _) = after_notifications(
      writer, root, state, previous, "literal POSIX backslash",
    )
    snapshot
  } else {
    previous
  }
  @fs.write_text("\{root}/docs/deep/edit.md", "EDIT")
  let (last, update) = after_notifications(
    writer, root, state, previous, "single-file edit",
  )
  assert_eq(update.scanned_directories, ["", "docs", "docs/deep"])
  assert_eq(update.scanned_files, 1)
  println("Single-file edit hashed \{update.scanned_files} file")
  (start, last)
}

///|
async fn after_notifications(
  writer : @index.Index,
  root : String,
  state : String,
  previous : @index.Snapshot,
  label : String,
) -> (@index.Snapshot, @index.Update) {
  let wanted = read_tree(root)
  let result = @async.with_timeout_opt(10000, () => {
    for ;; {
      let update = writer.poll()
      let snapshot = writer.snapshot()
      if observe_files(snapshot.files) == wanted {
        break (snapshot, update)
      }
    }
  })
  guard result is Some((snapshot, update)) else {
    println("Timed out waiting for \{label}")
    assert_eq(observe_files(writer.snapshot().files), wanted)
    raise Failure("watcher missed \{label}")
  }
  let reader = @index.open_reader(state)
  assert_eq(reader.snapshot(), snapshot)
  assert_eq(update.cursor, snapshot.cursor)
  let replay = reader.changes_since(previous.cursor)
  assert_eq(writer.changes_since(previous.cursor), replay)
  assert_replays(previous, snapshot, replay)
  println("Verified \{label}")
  (snapshot, update)
}
