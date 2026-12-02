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
    stored.state.has_valid_paths() else {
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
