///|
#derive(Debug, Eq)
priv struct ObservedFile {
  path : String
  size : Int64
  modified : (Int64, Int32)
  changed : (Int64, Int32)
  fingerprint : String
}

///|
async fn read_tree(root : String) -> Array[ObservedFile] {
  let files = []
  async fn visit(directory : String, prefix : String) {
    for name in @fs.readdir(directory) {
      let path = "\{prefix}\{name}"
      let absolute = "\{directory}/\{name}"
      match @fs.kind(absolute, follow_symlink=false) {
        Directory => visit(absolute, "\{path}/")
        Regular => {
          let contents = @fs.read_binary(absolute)
          let modified = @fs.mtime(absolute)
          let changed = @fs.ctime(absolute)
          let fingerprint = contents
            .iter()
            .fold(
              (hash, byte) => (hash ^ byte.to_uint64()) * 1099511628211UL,
              init=14695981039346656037UL,
            )
          files.push({
            path,
            size: contents.length().to_int64(),
            modified: (modified.sec(), modified.subsec_nanos()),
            changed: (changed.sec(), changed.subsec_nanos()),
            fingerprint: fingerprint.to_string(radix=16),
          })
        }
        _ => ()
      }
    }
  }
  visit(root, "")
  files.sort_by((left, right) => left.path.lexical_compare(right.path))
  files
}

///|
fn observe_files(files : Array[@index.FileRecord]) -> Array[ObservedFile] {
  files.map(file => {
    path: file.path,
    size: file.size,
    modified: (file.modified_sec, file.modified_ns),
    changed: (file.changed_sec, file.changed_ns),
    fingerprint: file.fingerprint,
  })
}

///|
fn assert_replays(
  start : @index.Snapshot,
  end : @index.Snapshot,
  replay : @index.Replay,
) -> Unit raise {
  guard replay is Changes(batches) && !batches.is_empty() else {
    raise Failure("expected replay across a changed snapshot")
  }
  let mut cursor = start.cursor
  let files = Map::from_array(start.files.map(file => (file.path, file)))
  for batch in batches {
    assert_false(batch.changes.is_empty())
    assert_false(batch.cursor == cursor)
    for change in batch.changes {
      match change {
        Added(file) => {
          assert_false(files.contains(file.path))
          files[file.path] = file
        }
        Modified(file) => {
          assert_true(files.contains(file.path))
          files[file.path] = file
        }
        Removed(path) => {
          assert_true(files.contains(path))
          files.remove(path)
        }
        Renamed(old~, new~) => {
          assert_true(files.contains(old))
          assert_false(files.contains(new.path))
          files.remove(old)
          files[new.path] = new
        }
      }
    }
    cursor = batch.cursor
  }
  let replayed = files.values().to_array()
  replayed.sort_by((left, right) => left.path.lexical_compare(right.path))
  assert_eq(replayed, end.files)
  assert_eq(cursor, end.cursor)
}
