///|
pub async fn lock_client(directory : String) -> @fs.File {
  @fs.mkdir(directory, recursive=true, allow_existing=true)
  let lock = @fs.open(
    "\{directory}/consumer.lock",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
  )
  errdefer lock.close()
  guard lock.try_lock(Exclusive) else {
    raise Failure("another example consumer is using \{directory}")
  }
  lock
}

///|
pub async fn read_optional(path : String) -> String? {
  Some(@fs.read_text(path)) catch {
    @os_error.OsError(NotFound, ..) => None
    error => raise error
  }
}

///|
pub async fn write_atomic(path : String, text : String) -> Unit {
  let temporary = "\{path}.tmp"
  errdefer @fs.remove(temporary, allow_missing=true)
  @fs.write_text(temporary, text, sync=Full)
  @fs.rename(temporary, path, replace=true)
}

///|
pub fn parent(path : String) -> String {
  match path.rev_find("/") {
    Some(separator) => path[:separator].to_owned()
    None => ""
  }
}

///|
pub fn changed_paths(batches : Array[@index.Batch]) -> @set.Set[String] {
  let paths = @set.Set([])
  for batch in batches {
    for change in batch.changes {
      match change {
        Added(file) | Modified(file) => paths.insert(file.path)
        Removed(path) => paths.insert(path)
        Renamed(old~, new~) => {
          paths.insert(old)
          paths.insert(new.path)
        }
      }
    }
  }
  paths
}
