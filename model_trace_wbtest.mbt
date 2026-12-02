///|
let index_test_paths : ReadOnlyArray[String] = [
  "A", "a", "aa/child.mbt", "src/main.mbt", "文档/改稿.md",
]

///|
#derive(Debug)
priv enum ModelStep {
  Write(slot~ : Int32, value~ : Int32)
  Delete(Int32)
  Retain(Int32)
  Rebuild
  Acknowledge(Int32)
}

///|
impl @qc.Arbitrary for ModelStep with fn arbitrary(size, rng) {
  let slots = @qc.int_range(0, index_test_paths.length(), inclusive=false)
  let values = @qc.int_range(0, 3, inclusive=true)
  @qc.frequency([
    (
      6U,
      slots.zip_with(values, (slot, value) => ModelStep::Write(slot~, value~)),
    ),
    (3U, slots.map(slot => Delete(slot))),
    (3U, @qc.int_range(0, 5, inclusive=true).map(count => Retain(count))),
    (1U, @qc.pure(Rebuild)),
    (2U, @qc.int_range(0, 1, inclusive=true).map(client => Acknowledge(client))),
  ]).run(size, rng)
}

///|
impl @qc.Shrink for ModelStep with fn shrink(self) {
  match self {
    Write(slot~, value~) =>
      @qc.Shrink::shrink((slot, value)).map(pair => {
        let (slot, value) = pair
        Write(slot~, value~)
      })
    Delete(slot) => @qc.Shrink::shrink(slot).map(slot => Delete(slot))
    Retain(count) => @qc.Shrink::shrink(count).map(count => Retain(count))
    Acknowledge(client) =>
      @qc.Shrink::shrink(client).map(client => Acknowledge(client))
    Rebuild => Iter::empty()
  }
}

///|
fn trace_replay(
  current : Cursor,
  ledger : Array[Batch],
  since : Cursor,
) -> Replay {
  if since.generation != current.generation || since.sequence > current.sequence {
    return ResnapshotRequired
  }
  let batches = ledger.filter(batch => batch.cursor.sequence > since.sequence)
  if batches.length().to_int64() == current.sequence - since.sequence {
    Changes(batches)
  } else {
    ResnapshotRequired
  }
}

///|
fn trace_failure(steps : Array[ModelStep]) -> String? {
  let files : Array[FileRecord?] = Array::make(index_test_paths.length(), None)
  let ledger : Array[Batch] = []
  let mut current : Cursor = { generation: "gen-start", sequence: 0L, }
  let clients = [current, current]
  let mut state = IndexState::empty(current.generation)
  let mut retained = 3
  for index, step in steps {
    let changes = []
    match step {
      Write(slot~, value~) => {
        let next = model_file(index_test_paths[slot], value.to_string())
        match files[slot] {
          None => changes.push(Added(next))
          Some(old) if old != next => changes.push(Modified(next))
          _ => ()
        }
        files[slot] = Some(next)
      }
      Delete(slot) =>
        if files[slot] is Some(file) {
          changes.push(Removed(file.path))
          files[slot] = None
        }
      Retain(count) => retained = count
      Rebuild => {
        current = { generation: "gen-\{index}", sequence: 0L, }
        state = IndexState::empty(current.generation)
        ledger.clear()
        for file in files {
          if file is Some(file) {
            changes.push(Added(file))
          }
        }
      }
      Acknowledge(client) => clients[client] = current
    }
    let expected_files = files.filter_map(file => file)
    if !changes.is_empty() {
      current = { ..current, sequence: current.sequence + 1L, }
      ledger.push({ cursor: current, changes, })
    }
    while ledger.length() > retained {
      ignore(ledger.remove(0))
    }
    if !(step is Acknowledge(_)) {
      let next = Map::from_array(
        expected_files.rev().map(file => (file.path, file)),
      )
      state = state.advance(next, [], retained)
    }
    let expected_snapshot : Snapshot = {
      files: expected_files,
      cursor: current,
    }
    let actual = state.snapshot()
    if actual != expected_snapshot {
      return Some(
        "step \{index}: expected \{Repr(expected_snapshot)}, got \{Repr(actual)}",
      )
    }
    if !state.valid() {
      return Some("step \{index}: invalid committed state")
    }
    for client, since in clients {
      let expected = trace_replay(current, ledger, since)
      let actual = state.changes_since(since)
      if actual != expected {
        return Some(
          "step \{index}, client \{client}: expected \{Repr(expected)}, got \{Repr(actual)}",
        )
      }
    }
    if state.changes_since({ ..current, sequence: current.sequence + 1L, }) !=
      ResnapshotRequired {
      return Some("step \{index}: accepted a future cursor")
    }
  }
  None
}

///|
test "snapshots and independent replay cursors follow an operation ledger" {
  @qc.check(
    (steps : Array[ModelStep]) => trace_failure(steps) is None,
    seed=2026120201UL,
    count=480U,
    max_size=48U,
    max_shrinks=200U,
    observe=steps => {
      [
        @qc.classify(steps.any(step => step is Retain(0)), "zero retention"),
        @qc.classify(steps.any(step => step is Rebuild), "generation reset"),
        @qc.classify(
          steps.any(step => step is Acknowledge(0)) &&
          steps.any(step => step is Acknowledge(1)),
          "both readers acknowledge",
        ),
      ]
    },
    counterexample_context=steps => trace_failure(steps).unwrap_or("passed"),
  )
}
