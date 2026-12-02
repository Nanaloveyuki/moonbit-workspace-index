///|
async fn index_fixture() -> (String, String, String) {
  let base = @fs.tmpdir(prefix="workspace-index-")
  let root = storage_path(base, "workspace")
  @fs.mkdir(root)
  (base, root, storage_path(base, "state"))
}

///|
async test "state location follows existing ancestors before creating new directories" {
  let (base, root, external) = index_fixture()
  defer @fs.remove(base, recursive=true)
  let linked = storage_path(base, "alias")
  @fs.symlink(target=root, linked)
  let nested = storage_path(linked, "new/nested")
  let rejected = try {
    let writer = Index::open(root, state_dir=nested)
    writer.close()
    false
  } catch {
    IndexError::StateInWorkspace(_) => true
    error => raise error
  }
  assert_true(rejected)
  assert_false(@fs.exists(storage_path(root, "new")))

  @fs.remove(linked)
  @fs.mkdir(external)
  let canonical = storage_path(external, "new/nested")
  @fs.symlink(target=external, linked)
  let writer = Index::open(root, state_dir=nested)
  defer writer.close()
  assert_eq(open_reader(canonical).snapshot(), writer.snapshot())
}

///|
async test "failed commit is invisible; the next poll reconciles despite consumed events" {
  let (base, root, state_dir) = index_fixture()
  defer @fs.remove(base, recursive=true)
  let file = storage_path(root, "entry.mbt")
  @fs.write_text(file, "before")
  let index = Index::open(root, state_dir~)
  defer index.close()
  let before = open_reader(state_dir)
  let cursor = before.snapshot().cursor
  let pending = storage_path(state_dir, "index.pending")
  @fs.mkdir(pending)
  @fs.write_text(file, "after")
  let failed = Ok(@async.with_timeout(8000, () => index.poll())) catch {
    error => Err(error)
  }
  guard failed is Err(@os_error.OsError(_)) else {
    fail("poll did not reach the failed disk commit: \{Repr(failed)}")
  }
  assert_eq(index.snapshot(), before.snapshot())
  assert_eq(open_reader(state_dir).snapshot(), before.snapshot())
  @fs.remove(pending)
  let update = index.poll()
  assert_eq(update.scanned_files, 1)
  let after = open_reader(state_dir)
  assert_eq(after.snapshot(), index.snapshot())
  assert_true(after.snapshot().cursor != cursor)
  assert_eq(before.changes_since(cursor), Changes([]))
  guard after.changes_since(cursor)
    is Changes([{ changes: [Modified(file)], .. }]) else {
    fail("expected one modification after recovery")
  }
  assert_eq(file.path, "entry.mbt")
}

///|
async test "watcher loss reconciles periodically and rebuild invalidates cursors" {
  let (base, root, state_dir) = index_fixture()
  defer @fs.remove(base, recursive=true)
  let index = Index::open(root, state_dir~, reconcile_interval_ms=100)
  defer index.close()
  let baseline = index.snapshot()
  index.drop_watcher()
  @fs.write_text(storage_path(root, "lost.md"), "offline")
  let update = @async.with_timeout(5000, () => index.poll())
  assert_eq(update.scanned_directories, [""])
  assert_true(update.cursor != baseline.cursor)
  guard index.changes_since(baseline.cursor)
    is Changes([{ changes: [Added(file)], .. }]) else {
    fail("missing change after watcher loss")
  }
  assert_eq(file.path, "lost.md")
  index.close()
  let rebuilt = Index::open(root, state_dir~, rebuild=true)
  defer rebuilt.close()
  assert_eq(rebuilt.snapshot().files, index.snapshot().files)
  assert_eq(rebuilt.changes_since(update.cursor), ResnapshotRequired)
}

///|
async test "one writer may publish while point-in-time readers keep their view" {
  let (base, root, state_dir) = index_fixture()
  defer @fs.remove(base, recursive=true)
  let index = Index::open(root, state_dir~)
  defer index.close()
  let before = open_reader(state_dir)
  let blocked = Ok(Index::open(root, state_dir~)) catch { error => Err(error) }
  guard blocked is Err(IndexError::WriterBusy(_)) else {
    if blocked is Ok(writer) {
      writer.close()
    }
    fail("expected second writer to be rejected")
  }
  @fs.write_text(storage_path(root, "new"), "new payload")
  let update = index.reconcile()
  assert_eq(before.snapshot().files, [])
  assert_eq(before.changes_since(before.snapshot().cursor), Changes([]))
  let after = open_reader(state_dir)
  assert_eq(after.snapshot().cursor, update.cursor)
  guard after.changes_since(before.snapshot().cursor)
    is Changes([{ changes: [Added(file)], .. }]) else {
    fail("the new reader must see the published batch")
  }
  assert_eq(file.path, "new")
}

///|
async test "closing a writer wakes an idle poll and releases the lock" {
  let (base, root, state_dir) = index_fixture()
  defer @fs.remove(base, recursive=true)
  let writer = Index::open(root, state_dir~, reconcile_interval_ms=60000)
  defer writer.close()
  @async.with_timeout(3000, () => {
    @async.with_task_group(group => {
      let waiting = group.spawn(() => {
        try {
          ignore(writer.poll())
          false
        } catch {
          IndexError::Closed => true
          error => raise error
        }
      })
      @async.pause()
      assert_true(writer.busy)
      @async.sleep(25)
      writer.close()
      assert_true(waiting.wait())
    })
  })
  let reopened = Index::open(root, state_dir~)
  defer reopened.close()
  assert_eq(reopened.snapshot(), writer.snapshot())
}

///|
async test "watcher rechecks a file changed during a full sweep before publication" {
  let (base, root, state_dir) = index_fixture()
  defer @fs.remove(base, recursive=true)
  let earlier = storage_path(root, "first.md")
  let later = storage_path(root, "second.md")
  @fs.write_text(earlier, "old")
  @fs.write_text(later, "old")
  let index = Index::open(root, state_dir~)
  defer index.close()
  let baseline = index.snapshot()
  index.reset_watcher()
  @async.with_task_group(group => {
    let mut scanning = false
    let scan = group.spawn(() => {
      scanning = true
      scan_workspace(index.root, index.state.files, None)
    })
    @async.pause()
    assert_true(scanning)
    assert_true(scan.try_wait() is None)
    @fs.write_text(earlier, "during")
    let first = scan.wait()
    // The second write guarantees the finished scan needs a watcher catch-up.
    @fs.write_text(later, "after")
    let update = index.recheck_and_commit(first)
    let snapshot = index.snapshot()
    assert_true(update.scanned_files > first.scanned_files)
    assert_true(snapshot.files[0].fingerprint != baseline.files[0].fingerprint)
    assert_eq(snapshot.files.map(file => file.size), [6L, 5L])
    assert_eq(open_reader(state_dir).snapshot(), snapshot)
  })
}
