///|
fn model_file(path : String, fingerprint : String) -> FileRecord {
  {
    path,
    size: 1L,
    modified_sec: 0L,
    modified_ns: 0,
    changed_sec: 0L,
    changed_ns: 0,
    fingerprint,
  }
}

///|
test "each cursor replays the committed snapshot from its own position" {
  let a = model_file("one/main.mbt", "a")
  let b = model_file("two/原稿.md", "b")
  let moved = model_file("three/原稿.md", "b")
  let modified = model_file(a.path, "c")
  let first = IndexState::empty("generation").advance(
    Map([(a.path, a), (b.path, b)]),
    [],
    3,
  )
  let start = first.snapshot()
  let second = first.advance(
    Map([(a.path, modified), (moved.path, moved)]),
    [(b.path, moved.path)],
    3,
  )
  let latest = second.advance(Map([(moved.path, moved)]), [], 3)
  guard latest.changes_since(start.cursor) is Changes([earlier, later]) else {
    fail("expected both retained batches")
  }
  assert_eq(earlier.changes, [
    Modified(modified),
    Renamed(old=b.path, new=moved),
  ])
  assert_eq(earlier.cursor, second.snapshot().cursor)
  assert_eq(later.changes, [Removed(a.path)])
  assert_eq(later.cursor, latest.snapshot().cursor)
  assert_eq(latest.changes_since(earlier.cursor), Changes([later]))
  assert_eq(latest.changes_since(later.cursor), Changes([]))
  let files = Map::from_array(start.files.map(file => (file.path, file)))
  for batch in [earlier, later] {
    for change in batch.changes {
      match change {
        Added(file) | Modified(file) => files[file.path] = file
        Removed(path) => files.remove(path)
        Renamed(old~, new~) => {
          files.remove(old)
          files[new.path] = new
        }
      }
    }
  }
  assert_eq(files.values().to_array(), latest.snapshot().files)
}

///|
test "retention cuts off only cursors whose next batch is unavailable" {
  let initial = IndexState::empty("generation")
  let a = model_file("a", "a")
  let b = model_file("a", "b")
  let first = initial.advance({ "a": a }, [], 2)
  let second = first.advance({ "a": b }, [], 1)
  assert_eq(second.changes_since(initial.snapshot().cursor), ResnapshotRequired)
  assert_eq(
    second.changes_since(first.snapshot().cursor),
    Changes([{ changes: [Modified(b)], cursor: second.snapshot().cursor, }]),
  )
  assert_eq(first.changes_since(second.snapshot().cursor), ResnapshotRequired)
  assert_eq(
    second.changes_since(IndexState::empty("new generation").snapshot().cursor),
    ResnapshotRequired,
  )
  let zero = second.advance({ "a": b }, [], 0)
  assert_eq(zero.snapshot(), second.snapshot())
  assert_eq(zero.changes_since(first.snapshot().cursor), ResnapshotRequired)
  assert_eq(zero.changes_since(second.snapshot().cursor), Changes([]))
  let deleted = zero.advance(Map([]), [], 0)
  assert_eq(deleted.changes_since(zero.snapshot().cursor), ResnapshotRequired)
  assert_eq(deleted.changes_since(deleted.snapshot().cursor), Changes([]))
}

///|
test "conflicting and stale hints fall back to path changes" {
  let source = model_file("a", "a")
  let moved = model_file("b", "a")
  let replacement = model_file("b", "b")
  let before = { "a": source }
  let after = { "b": moved }
  assert_eq(diff_files(before, after, [("a", "b")]), [
    Renamed(old="a", new=moved),
  ])
  assert_eq(diff_files(before, after, [("a", "b"), ("a", "gone")]), [
    Removed("a"),
    Added(moved),
  ])
  assert_eq(diff_files(before, after, [("a", "b"), ("unknown", "b")]), [
    Removed("a"),
    Added(moved),
  ])
  assert_eq(diff_files(before, { "b": replacement }, [("a", "b")]), [
    Removed("a"),
    Added(replacement),
  ])
}

///|
test "snapshots and replay results cannot mutate committed state" {
  let initial = IndexState::empty("generation")
  let cursor = initial.snapshot().cursor
  let a = model_file("original", "a")
  let next_files = Map([(a.path, a)])
  let state = initial.advance(next_files, [], 1)
  next_files.clear()
  state.snapshot().files.clear()
  guard state.changes_since(cursor) is Changes([batch]) else {
    fail("expected one batch")
  }
  batch.changes.clear()
  assert_eq(state.snapshot().files, [a])
  assert_eq(
    state.changes_since(cursor),
    Changes([{ cursor: state.snapshot().cursor, changes: [Added(a)], }]),
  )
}

///|
test "a rename chain can leave a new file at its intermediate path" {
  let original = model_file("a.md", "same")
  let replacement = model_file("b.md", "same")
  let moved = model_file("c.md", "same")
  assert_eq(
    diff_files({ "a.md": original }, { "b.md": replacement, "c.md": moved }, [
      ("a.md", "b.md"),
      ("b.md", "c.md"),
    ]),
    [Removed("a.md"), Added(replacement), Added(moved)],
  )
}

///|
test "durable state and caller cursor round trip without integer truncation" {
  let initial = {
    ..IndexState::empty("generation"),
    sequence: 9007199254740993L,
  }
  let file = model_file("α/file.mbt", "a")
  let next = initial.advance(Map([(file.path, file)]), [], 1)
  let saved = @json.to_json(next).stringify()
  let reopened : IndexState = @json.from_json(@json.parse(saved))
  assert_true(reopened.valid())
  let cursor = Cursor::decode(initial.snapshot().cursor.encode())
  assert_eq(reopened.snapshot(), next.snapshot())
  let replayed = reopened.changes_since(cursor)
  assert_eq(
    replayed,
    Changes([{ cursor: reopened.snapshot().cursor, changes: [Added(file)], }]),
  )
  let invalid = Some(
    Cursor::decode("{\"generation\":\"generation\",\"sequence\":\"-1\"}"),
  ) catch {
    _ => None
  }
  assert_eq(invalid, None)
}
