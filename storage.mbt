///|
#derive(ToJson, FromJson)
priv struct StoredIndex {
  schema : Int32
  root : String
  state : IndexState
}

///|
fn storage_path(dir : String, name : String) -> String {
  @path.Path(dir).join(Path(name)).to_string()
}

///|
fn valid_stored_path(path : String) -> Bool {
  if path.contains("\u0000") {
    return false
  }
  if @async.platform is Windows && (path.contains("\\") || path.contains(":")) {
    return false
  }
  for component in path.split("/") {
    if component is ("" | "." | "..") {
      return false
    }
  }
  true
}

///|
fn IndexState::has_valid_paths(self : IndexState) -> Bool {
  for path in self.files.keys() {
    if !valid_stored_path(path) {
      return false
    }
  }
  for batch in self.history {
    for change in batch.changes {
      let valid = match change {
        Added(file) | Modified(file) => valid_stored_path(file.path)
        Removed(path) => valid_stored_path(path)
        Renamed(old~, new~) =>
          valid_stored_path(old) && valid_stored_path(new.path)
      }
      if !valid {
        return false
      }
    }
  }
  true
}

///|
priv enum RecordedFile {
  Missing
  Present
  Known(FileRecord)
}

///|
fn RecordedFile::matches(self : RecordedFile, file : FileRecord) -> Bool {
  match self {
    Missing => false
    Present => true
    Known(current) => current == file
  }
}

///|
fn IndexState::has_consistent_history(self : IndexState) -> Bool {
  let earlier : Map[String, RecordedFile] = Map([])
  fn at(path : String) -> RecordedFile {
    match earlier.get(path) {
      Some(version) => version
      None => self.files.get(path).map(file => Known(file)).unwrap_or(Missing)
    }
  }
  // Walk backwards. A modification or removal can hide an older file's metadata.
  for batch in self.history.rev_iter() {
    for change in batch.changes.rev_iter() {
      match change {
        Added(file) if at(file.path).matches(file) =>
          earlier[file.path] = Missing
        Modified(file) if at(file.path).matches(file) =>
          earlier[file.path] = Present
        Removed(path) if at(path) is Missing => earlier[path] = Present
        Renamed(old~, new~) if at(old) is Missing && at(new.path).matches(new) => {
          earlier[new.path] = Missing
          earlier[old] = Present
        }
        _ => return false
      }
    }
  }
  if self.sequence == self.history.length().to_int64() {
    return earlier.values().all(version => version is Missing) &&
      self.files.keys().all(path => earlier.contains(path))
  }
  true
}

///|
async fn read_committed(dir : String) -> StoredIndex? {
  let path = storage_path(dir, "index.json")
  let text = @fs.read_text(path) catch {
    @os_error.OsError(NotFound, ..) => return None
    error => raise error
  }
  let stored : StoredIndex = @json.from_json(
    @json.parse(text, reject_duplicate_keys=true),
  ) catch {
    _ => raise IndexError::InvalidState(path)
  }
  guard stored.schema == 1 &&
    stored.root != "" &&
    stored.state.valid() &&
    stored.state.has_valid_paths() &&
    stored.state.has_consistent_history() else {
    raise IndexError::InvalidState(path)
  }
  Some(stored)
}

///|
async fn write_committed(
  dir : String,
  root : String,
  state : IndexState,
) -> Unit {
  let pending = storage_path(dir, "index.pending")
  let destination = storage_path(dir, "index.json")
  let stored : StoredIndex = { schema: 1, root, state, }
  // The writer lock guards the pending file, including leftovers after a crash.
  @fs.write_text(pending, @json.to_json(stored).stringify(), sync=Full)
  @fs.rename(pending, destination, replace=true)
}

///|
/// A point-in-time view of a committed index. Reopen it to see newer batches.
struct Reader {
  state : IndexState
}

///|
pub async fn open_reader(state_dir : String) -> Reader {
  guard read_committed(state_dir) is Some(stored) else {
    raise IndexError::StateMissing(state_dir)
  }
  { state: stored.state, }
}

///|
pub fn Reader::snapshot(self : Reader) -> Snapshot {
  self.state.snapshot()
}

///|
pub fn Reader::changes_since(self : Reader, cursor : Cursor) -> Replay {
  self.state.changes_since(cursor)
}
