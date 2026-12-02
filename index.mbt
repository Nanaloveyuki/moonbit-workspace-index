///|
#derive(Debug)
pub(all) suberror IndexError {
  InvalidOptions
  StateInWorkspace(String)
  InvalidState(String)
  StateMissing(String)
  WrongWorkspace(expected~ : String, actual~ : String)
  WriterBusy(String)
  EntropyUnavailable
  Closed
  UpdateInProgress
}

///|
#derive(Debug)
pub struct Update {
  cursor : Cursor
  scanned_directories : Array[String]
  scanned_files : Int32
}

///|
struct Index {
  root : String
  state_dir : String
  lock : @fs.File
  retain_batches : Int32
  reconcile_interval_ms : Int32
  mut state : IndexState
  mut watcher : @fs.Watcher?
  mut idle_timer : @async.Timer?
  mut needs_full_scan : Bool
  mut next_reconcile : Int64
  mut busy : Bool
  mut closed : Bool
}

///|
let watcher_max_debounce_ms : Int32 = 100

///|
fn check_state_location(root : String, state_dir : String) -> Unit raise {
  let relative = @path.Path(state_dir).relative(base=Path(root))
  let text = relative.to_string()
  guard relative.is_absolute() ||
    text == ".." ||
    text.has_prefix("..\{@path.sep}") else {
    raise IndexError::StateInWorkspace(state_dir)
  }
}

///|
async fn prepare_state_location(root : String, state_dir : String) -> String {
  let requested = @path.Path(state_dir).resolve()
  check_state_location(root, requested.to_string())
  let missing = []
  let existing = for path = requested {
    let spelling = @fs.realpath(path.to_string()) catch {
      @os_error.OsError(NotFound, ..) as error => {
        let parent = path.dirname()
        guard parent != path else { raise error }
        missing.push(path.basename().to_owned())
        continue parent
      }
      error => raise error
    }
    break @path.Path(spelling)
  }
  let mut resolved = existing
  for i in missing.length()>..0 {
    resolved = resolved.join(Path(missing[i]))
  }
  let dir = resolved.to_string()
  check_state_location(root, dir)
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  let canonical = @fs.realpath(dir)
  check_state_location(root, canonical)
  canonical
}

///|
/// Open the writer, install a watcher, and reconcile any changes since the last commit.
/// `rebuild=true` starts a new cursor generation after a successful reconciliation.
pub async fn Index::open(
  root : String,
  state_dir~ : String,
  retain_batches~ : Int32 = 128,
  reconcile_interval_ms~ : Int32 = 30000,
  rebuild~ : Bool = false,
) -> Index {
  guard retain_batches >= 0 && reconcile_interval_ms > 0 else {
    raise IndexError::InvalidOptions
  }
  let root = @fs.realpath(root)
  guard @fs.kind(root) is Directory else {
    raise Failure("workspace root is no longer a directory: \{root}")
  }
  let state_dir = prepare_state_location(root, state_dir)
  let lock = @fs.open(
    storage_path(state_dir, "writer.lock"),
    mode=ReadWrite,
    create_mode=OpenOrCreate,
  )
  errdefer lock.close()
  guard lock.try_lock(Exclusive) else {
    raise IndexError::WriterBusy(state_dir)
  }
  @fs.remove(storage_path(state_dir, "index.pending"), allow_missing=true)
  let stored = if rebuild { None } else { read_committed(state_dir) }
  let state = match stored {
    Some(stored) => {
      guard stored.root == root else {
        raise IndexError::WrongWorkspace(expected=stored.root, actual=root)
      }
      stored.state
    }
    None => {
      guard @env.rand(16) is Some(random) else {
        raise IndexError::EntropyUnavailable
      }
      IndexState::empty(@hex.encode(random))
    }
  }
  let self : Index = {
    root,
    state_dir,
    lock,
    retain_batches,
    reconcile_interval_ms,
    state,
    watcher: None,
    idle_timer: None,
    needs_full_scan: true,
    next_reconcile: 0L,
    busy: false,
    closed: false,
  }
  errdefer self.drop_watcher()
  self.reconcile_locked(force_commit=stored is None) |> ignore
  self
}

///|
pub fn Index::snapshot(self : Index) -> Snapshot {
  self.state.snapshot()
}

///|
pub fn Index::changes_since(self : Index, cursor : Cursor) -> Replay {
  self.state.changes_since(cursor)
}

///|
fn Index::drop_watcher(self : Index) -> Unit {
  if self.watcher is Some(watcher) {
    self.watcher = None
    watcher.close()
  }
}

///|
pub fn Index::close(self : Index) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  if self.idle_timer is Some(timer) {
    timer.cancel(err=IndexError::Closed)
  }
  if !self.busy {
    self.drop_watcher()
    self.lock.close()
  }
}

///|
fn Index::begin_update(self : Index) -> Unit raise IndexError {
  guard !self.closed else { raise Closed }
  guard !self.busy else { raise UpdateInProgress }
  self.busy = true
}

///|
fn Index::end_update(self : Index) -> Unit {
  self.busy = false
  if self.closed {
    self.drop_watcher()
    self.lock.close()
  }
}

///|
async fn Index::reset_watcher(self : Index) -> Unit {
  self.drop_watcher()
  let watcher = @fs.Watcher(
    self.root,
    max_debounce_delay=watcher_max_debounce_ms,
    ignored_paths=ignored_workspace_path,
  ) catch {
    error => {
      if @async.is_being_cancelled() {
        raise error
      }
      return
    }
  }
  guard !self.closed else {
    watcher.close()
    raise IndexError::Closed
  }
  self.watcher = Some(watcher)
}

///|
async fn Index::wait_events(
  self : Index,
  timeout : Int32,
) -> Array[@fs.FsEvent]? {
  guard !self.closed else { raise IndexError::Closed }
  let timer = @async.Timer(timeout)
  self.idle_timer = Some(timer)
  defer {
    self.idle_timer = None
  }
  let mut events = None
  try {
    if self.watcher is Some(watcher) {
      @async.with_task_group(group => {
        group.spawn_bg(no_wait=true, () => {
          timer.wait()
          group.return_immediately()
        })
        events = Some(watcher.wait())
      })
    } else {
      timer.wait()
    }
  } catch {
    error => {
      if @async.is_being_cancelled() {
        raise error
      }
      if self.closed {
        raise IndexError::Closed
      }
      self.drop_watcher()
      self.needs_full_scan = true
      return None
    }
  }
  events
}

///|
fn record_rename_hints(
  events : Array[@fs.FsEvent],
  hints : Array[(String, String)],
) -> Unit {
  for event in events {
    if event is Rename(old~, new~) {
      hints.push((old, new))
    }
  }
}

///|
async fn Index::commit_scan(
  self : Index,
  scan : Scan,
  rename_hints : Array[(String, String)],
  force_commit~ : Bool = false,
) -> Update {
  guard !self.closed else { raise IndexError::Closed }
  let next = self.state.advance(scan.files, rename_hints, self.retain_batches)
  if force_commit ||
    next.sequence != self.state.sequence ||
    next.history.length() != self.state.history.length() {
    @async.protect_from_cancel(() => {
      write_committed(self.state_dir, self.root, next)
      self.state = next
    })
  }
  self.needs_full_scan = false
  {
    cursor: { generation: next.generation, sequence: next.sequence, },
    scanned_directories: scan.scanned_directories,
    scanned_files: scan.scanned_files,
  }
}

///|
async fn Index::reconcile_locked(
  self : Index,
  force_commit~ : Bool = false,
) -> Update {
  self.needs_full_scan = true
  self.reset_watcher()
  let first = scan_workspace(self.root, self.state.files, None)
  let update = self.recheck_and_commit(first, force_commit~)
  self.next_reconcile = @async.now() + self.reconcile_interval_ms.to_int64()
  update
}

///|
async fn Index::recheck_and_commit(
  self : Index,
  first : Scan,
  force_commit~ : Bool = false,
) -> Update {
  let mut files = first.files
  let mut scanned_files = first.scanned_files
  let directories : Map[String, Unit] = Map([])
  for directory in first.scanned_directories {
    directories[directory] = ()
  }
  let rename_hints = []
  // Bound the startup drain so ongoing writes cannot prevent the first commit.
  for _ in 0..<4 {
    guard self.watcher is Some(_) else { break }
    let events = self.wait_events(watcher_max_debounce_ms + 50)
    if events is None && self.watcher is Some(_) {
      break
    }
    if events is Some(batch) {
      record_rename_hints(batch, rename_hints)
    }
    let scan = scan_workspace(self.root, files, events)
    files = scan.files
    scanned_files += scan.scanned_files
    for directory in scan.scanned_directories {
      directories[directory] = ()
    }
  }
  let scanned_directories = directories.keys().to_array()
  scanned_directories.sort()
  self.commit_scan(
    { files, scanned_directories, scanned_files, },
    rename_hints,
    force_commit~,
  )
}

///|
/// Reconcile the entire workspace and publish its net changes.
pub async fn Index::reconcile(self : Index) -> Update {
  self.begin_update()
  defer self.end_update()
  self.reconcile_locked()
}

///|
/// Wait for a watcher batch or the periodic reconciliation deadline, then commit.
pub async fn Index::poll(self : Index) -> Update {
  self.begin_update()
  defer self.end_update()
  let remaining = self.next_reconcile - @async.now()
  if self.needs_full_scan || remaining <= 0L {
    return self.reconcile_locked()
  }
  let timeout = Int64::min(remaining, self.reconcile_interval_ms.to_int64()).to_int()
  guard self.wait_events(timeout) is Some(events) else {
    return self.reconcile_locked()
  }
  // Once a watcher batch has been consumed, any failed scan or write needs a full retry.
  self.needs_full_scan = true
  let scan = scan_workspace(self.root, self.state.files, Some(events))
  let rename_hints = []
  record_rename_hints(events, rename_hints)
  self.commit_scan(scan, rename_hints)
}
