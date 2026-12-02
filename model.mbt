///|
#derive(Debug, Eq, ToJson, FromJson)
pub struct FileRecord {
  path : String
  size : Int64
  modified_sec : Int64
  modified_ns : Int32
  changed_sec : Int64
  changed_ns : Int32
  fingerprint : String
}

///|
#derive(Debug, Eq, ToJson, FromJson)
pub struct Cursor {
  priv generation : String
  priv sequence : Int64
}

///|
/// Serialize a cursor after processing its snapshot or batch successfully.
pub fn Cursor::encode(self : Cursor) -> String {
  @json.to_json(self).stringify()
}

///|
pub fn Cursor::decode(encoded : String) -> Cursor raise {
  let cursor : Cursor = @json.from_json(
    @json.parse(encoded, reject_duplicate_keys=true),
  )
  guard cursor.generation != "" && cursor.sequence >= 0L else {
    raise Failure("invalid workspace index cursor")
  }
  cursor
}

///|
#derive(Debug, Eq)
pub struct Snapshot {
  files : Array[FileRecord]
  cursor : Cursor
}

///|
#derive(Debug, Eq, ToJson, FromJson)
pub struct Batch {
  changes : Array[Change]
  cursor : Cursor
}

///|
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum Change {
  Added(FileRecord)
  Removed(String)
  Modified(FileRecord)
  Renamed(old~ : String, new~ : FileRecord)
}

///|
#derive(Debug, Eq)
pub(all) enum Replay {
  Changes(Array[Batch])
  ResnapshotRequired
}

///|
#derive(ToJson, FromJson)
priv struct IndexState {
  generation : String
  sequence : Int64
  files : Map[String, FileRecord]
  history : Array[Batch]
}

///|
fn IndexState::empty(generation : String) -> Self {
  { generation, sequence: 0L, files: Map([]), history: [], }
}

///|
fn IndexState::valid(self : Self) -> Bool {
  let oldest = self.sequence - self.history.length().to_int64()
  guard self.generation != "" && self.sequence >= 0L && oldest >= 0L else {
    return false
  }
  for path, file in self.files {
    if path == "" || path != file.path {
      return false
    }
  }
  for index, batch in self.history {
    if batch.cursor.generation != self.generation ||
      batch.cursor.sequence != oldest + index.to_int64() + 1L ||
      batch.changes.is_empty() {
      return false
    }
  }
  true
}

///|
fn IndexState::snapshot(self : Self) -> Snapshot {
  let files = self.files.values().to_array()
  files.sort_by((left, right) => left.path.lexical_compare(right.path))
  { files, cursor: { generation: self.generation, sequence: self.sequence, }, }
}

///|
fn IndexState::changes_since(self : Self, cursor : Cursor) -> Replay {
  let oldest = self.sequence - self.history.length().to_int64()
  guard cursor.generation == self.generation &&
    cursor.sequence >= 0L &&
    cursor.sequence >= oldest &&
    cursor.sequence <= self.sequence else {
    return ResnapshotRequired
  }
  let replay = self.history[(cursor.sequence - oldest).to_int():].map(batch => {
    cursor: batch.cursor,
    changes: batch.changes.copy(),
  })
  Changes(replay)
}

///|
fn IndexState::advance(
  self : Self,
  next_files : Map[String, FileRecord],
  rename_hints : Array[(String, String)],
  retain_batches : Int32,
) -> Self {
  let changes = diff_files(self.files, next_files, rename_hints)
  let capacity = Int32::max(0, retain_batches)
  if changes.is_empty() {
    if self.history.length() <= capacity {
      return self
    }
    let history = self.history[self.history.length() - capacity:].to_owned()
    return { ..self, history, }
  }
  let sequence = self.sequence + 1L
  let history = if capacity == 0 {
    []
  } else {
    let start = Int32::max(0, self.history.length() - (capacity - 1))
    let pending = self.history[start:].to_owned()
    pending.push({
      changes,
      cursor: { generation: self.generation, sequence, },
    })
    pending
  }
  { generation: self.generation, sequence, history, files: next_files.copy(), }
}

///|
fn Change::sort_path(self : Change) -> String {
  match self {
    Added(file) | Modified(file) => file.path
    Removed(path) | Renamed(old=path, ..) => path
  }
}

///|
fn put_rename_hint(
  endpoints : Map[String, String?],
  path : String,
  other : String,
) -> Unit {
  match endpoints.get(path) {
    None => endpoints[path] = Some(other)
    Some(Some(previous)) if previous != other => endpoints[path] = None
    _ => ()
  }
}

///|
fn diff_files(
  before : Map[String, FileRecord],
  after : Map[String, FileRecord],
  rename_hints : Array[(String, String)],
) -> Array[Change] {
  let changes = []
  let destinations : Map[String, String?] = Map([])
  let origins : Map[String, String?] = Map([])
  let renamed_targets : Map[String, Unit] = Map([])
  for pair in rename_hints {
    let (old, new) = pair
    put_rename_hint(destinations, old, new)
    put_rename_hint(origins, new, old)
  }
  for path, old in before {
    if after.contains(path) {
      continue
    }
    // A path reused across hints may refer to a different file.
    if destinations.get(path) is Some(Some(target)) &&
      origins.get(target) is Some(Some(_)) &&
      !origins.contains(path) &&
      !destinations.contains(target) &&
      !before.contains(target) &&
      after.get(target) is Some(new) &&
      old.size == new.size &&
      old.fingerprint == new.fingerprint {
      changes.push(Renamed(old=path, new~))
      renamed_targets[target] = ()
    } else {
      changes.push(Removed(path))
    }
  }
  for path, file in after {
    if renamed_targets.contains(path) {
      continue
    }
    match before.get(path) {
      None => changes.push(Added(file))
      Some(old) if old != file => changes.push(Modified(file))
      _ => ()
    }
  }
  changes.sort_by((left, right) => {
    left.sort_path().lexical_compare(right.sort_path())
  })
  changes
}
