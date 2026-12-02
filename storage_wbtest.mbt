///|
async test "readers reject retained changes that cannot lead to the committed snapshot" {
  let state_dir = @fs.tmpdir(prefix="workspace-index-history-")
  defer @fs.remove(state_dir, recursive=true)
  let initial : FileRecord = {
    path: "src/file.mbt",
    size: 1L,
    modified_sec: 0L,
    modified_ns: 0,
    changed_sec: 0L,
    changed_ns: 0,
    fingerprint: "first",
  }
  let latest = { ..initial, size: 2L, fingerprint: "second", }
  let state = IndexState::empty("generation")
    .advance(Map([(initial.path, initial)]), [], 2)
    .advance(Map([(latest.path, latest)]), [], 2)
  write_committed(state_dir, "workspace", state)
  assert_eq(open_reader(state_dir).snapshot(), state.snapshot())

  let wrong_path = { ..initial, path: "src/other.mbt", }
  let corrupt = [
    [state.history[0], { ..state.history[1], changes: [Modified(initial)], }],
    [{ ..state.history[0], changes: [Modified(wrong_path)], }, state.history[1]],
  ]
  for history in corrupt {
    write_committed(state_dir, "workspace", { ..state, history, })
    let rejected = try {
      ignore(open_reader(state_dir))
      false
    } catch {
      IndexError::InvalidState(_) => true
      error => raise error
    }
    assert_true(rejected)
  }
}
