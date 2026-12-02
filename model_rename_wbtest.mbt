///|
#derive(Debug)
priv enum RenameCase {
  Unique
  ConflictingOrigin
  ConflictingTarget
  StaleFingerprint
  StaleSize
  ReplacedTarget
  AtomicSwap
  ChainThroughOrigin
  ChainThroughTarget
}

///|
#derive(Debug)
priv struct RenameTrial {
  kind : RenameCase
  origin_slot : Int32
  offset : Int32
  payload : Int32
  repeated : Int32
}

///|
impl @qc.Arbitrary for RenameTrial with fn arbitrary(size, rng) {
  let kind = @qc.elements([
    Unique,
    ConflictingOrigin,
    ConflictingTarget,
    StaleFingerprint,
    StaleSize,
    ReplacedTarget,
    AtomicSwap,
    ChainThroughOrigin,
    ChainThroughTarget,
  ]).run(size, rng)
  let origin_slot = @qc.int_range(0, index_test_paths.length(), inclusive=false).run(
    size, rng,
  )
  let offset = @qc.int_range(0, index_test_paths.length() - 2, inclusive=false).run(
    size, rng,
  )
  let payload = @qc.int_range(0, 1024, inclusive=true).run(size, rng)
  let repeated = @qc.int_range(0, 3, inclusive=true).run(size, rng)
  { kind, origin_slot, offset, payload, repeated, }
}

///|
impl @qc.Shrink for RenameTrial with fn shrink(self) {
  @qc.Shrink::shrink(
    (self.origin_slot, self.offset, self.payload, self.repeated),
  ).map(values => {
    let (origin_slot, offset, payload, repeated) = values
    { kind: self.kind, origin_slot, offset, payload, repeated, }
  })
}

///|
fn rename_trial_failure(trial : RenameTrial) -> String? {
  let count = index_test_paths.length()
  let origin = index_test_paths[trial.origin_slot]
  let target = index_test_paths[(trial.origin_slot + trial.offset + 1) % count]
  let rival = index_test_paths[(trial.origin_slot + trial.offset + 2) % count]
  let original = model_file(origin, trial.payload.to_string())
  let moved = { ..original, path: target, changed_ns: trial.payload, }
  let other = model_file(target, "different")
  let link = (origin, target)
  let added = [Removed(origin), Added(moved)]
  let (before, after, hints, expected) = match trial.kind {
    Unique => ([original], [moved], [link], [Renamed(old=origin, new=moved)])
    ConflictingOrigin => ([original], [moved], [link, (origin, rival)], added)
    ConflictingTarget => ([original], [moved], [link, (rival, target)], added)
    StaleFingerprint =>
      ([original], [other], [link], [Removed(origin), Added(other)])
    StaleSize => {
      let grown = { ..moved, size: moved.size + 1L, }
      ([original], [grown], [link], [Removed(origin), Added(grown)])
    }
    ReplacedTarget =>
      ([original, other], [moved], [link], [Removed(origin), Modified(moved)])
    AtomicSwap => {
      let swapped = { ..other, path: origin, }
      (
        [original, other],
        [swapped, moved],
        [link, (target, origin)],
        [Modified(swapped), Modified(moved)],
      )
    }
    ChainThroughOrigin => {
      let replaced = { ..original, path: rival, }
      (
        [original, replaced],
        [moved],
        [(rival, origin), link],
        [Removed(rival), Removed(origin), Added(moved)],
      )
    }
    ChainThroughTarget => {
      let moved_on = { ..moved, path: rival, }
      (
        [original],
        [moved, moved_on],
        [link, (target, rival)],
        [Removed(origin), Added(moved), Added(moved_on)],
      )
    }
  }
  let from = Map::from_array(before.map(file => (file.path, file)))
  let to = Map::from_array(after.map(file => (file.path, file)))
  let changes = diff_files(from, to, hints)
  if changes.length() != expected.length() ||
    !expected.all(change => changes.contains(change)) {
    return Some(
      "hints \{Repr(hints)}: expected \{Repr(expected)}, got \{Repr(changes)}",
    )
  }
  let permuted = hints.rev()
  for _ in 0..<trial.repeated {
    permuted.push(link)
  }
  if diff_files(from, to, permuted) != changes {
    return Some("hint order or repetition changed the diff")
  }
  None
}

///|
test "rename hints preserve unambiguous moves and fall back on conflicting evidence" {
  @qc.check(
    (trial : RenameTrial) => rename_trial_failure(trial) is None,
    seed=2026120202UL,
    count=360U,
    max_size=32U,
    max_shrinks=150U,
    observe=trial => [@qc.collect(trial.kind)],
    counterexample_context=trial => {
      rename_trial_failure(trial).unwrap_or("passed")
    },
  )
}
