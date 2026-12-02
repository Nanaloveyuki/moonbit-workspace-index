///|
priv struct Scan {
  files : Map[String, FileRecord]
  scanned_directories : Array[String]
  scanned_files : Int32
}

///|
priv enum ScanScope {
  Subtree
  Selected(Map[String, ScanScope])
}

///|
priv struct Scanner {
  root : String
  previous : Map[String, FileRecord]
  found : Map[String, FileRecord]
  replaced : Map[StringView, Unit]
  directories : Array[String]
  buffer : FixedArray[Byte]
  mut file_count : Int32
}

///|
fn ignored_workspace_path(path : String) -> Bool {
  let first = match path.split_once("/") {
    Some((first, _)) => first
    None => path[:]
  }
  if @async.platform is Windows {
    first.to_owned().to_lower() is (".git" | "_build")
  } else {
    first is (".git" | "_build")
  }
}

///|
fn join_relative(parent : String, name : String) -> String {
  if parent is "" {
    name
  } else {
    "\{parent}/\{name}"
  }
}

///|
fn add_scope(children : Map[String, ScanScope], path : StringView) -> Unit {
  match path.split_once("/") {
    None => children[path.to_owned()] = Subtree
    Some((first, rest)) => {
      let name = first.to_owned()
      match children.get(name) {
        Some(Subtree) => ()
        Some(Selected(nested)) => add_scope(nested, rest)
        None => {
          let nested = Map([])
          add_scope(nested, rest)
          children[name] = Selected(nested)
        }
      }
    }
  }
}

///|
fn event_scope(events : Array[@fs.FsEvent]) -> ScanScope {
  let children = Map([])
  fn add(path : String) -> Bool {
    if path is "" {
      return true
    }
    if ignored_workspace_path(path) {
      return false
    }
    for component in path.split("/") {
      if component is ("" | "." | "..") {
        return true
      }
      if @async.platform is Windows &&
        (component.contains_char('\\') || component.contains_char(':')) {
        return true
      }
    }
    add_scope(children, path[:])
    false
  }
  for event in events {
    let full = match event {
      Modify(path) | Create(path) | Remove(path) => add(path)
      Rename(old~, new~) => add(old) || add(new)
    }
    if full {
      return Subtree
    }
  }
  Selected(children)
}

///|
fn covered_by(replaced : Map[StringView, Unit], path : StringView) -> Bool {
  if replaced.contains(path) {
    return true
  }
  match path.rev_split_once("/") {
    Some((parent, _)) => covered_by(replaced, parent)
    None => false
  }
}

///|
fn scan_root(root : String) -> String {
  guard @async.platform is Windows else { root }
  let root = @path.Path(root).normalize().to_string()
  if root.has_prefix("\\\\?\\") || root.has_prefix("\\\\.\\") {
    root
  } else if root.strip_prefix("\\\\") is Some(unc) {
    "\\\\?\\UNC\\\{unc}"
  } else {
    "\\\\?\\\{root}"
  }
}

///|
fn Scanner::absolute(self : Scanner, path : String) -> String {
  @path.Path(self.root).join(Path(path)).to_string()
}

///|
async fn Scanner::read_file(self : Scanner, relative : String) -> FileRecord? {
  let path = self.absolute(relative)
  for _ in 0..<3 {
    let file = @fs.open(path, mode=ReadOnly)
    defer file.close()
    guard file.kind() is Regular &&
      @fs.kind(path, follow_symlink=false) is Regular else {
      return None
    }
    let size = file.size()
    let modified = file.mtime()
    let changed = file.ctime()
    let mut hash = 14695981039346656037UL
    let mut total = 0L
    while total <= size {
      let count = file.read_into(self.buffer.mut_view())
      if count is 0 {
        break
      }
      for i in 0..<count {
        hash = (hash ^ self.buffer[i].to_uint64()) * 1099511628211UL
      }
      total += count.to_int64()
    }
    if total == size &&
      file.size() == size &&
      file.mtime() == modified &&
      file.ctime() == changed {
      return Some({
        path: relative,
        size,
        modified_sec: modified.sec(),
        modified_ns: modified.subsec_nanos(),
        changed_sec: changed.sec(),
        changed_ns: changed.subsec_nanos(),
        fingerprint: hash.to_string(radix=16),
      })
    }
  }
  raise Failure("file changed repeatedly while scanning: \{relative}")
}

///|
async fn Scanner::visit(
  self : Scanner,
  path : String,
  scope : ScanScope,
) -> Unit {
  let kind = @fs.kind(self.absolute(path), follow_symlink=false) catch {
    @os_error.OsError(NotFound | NotDirectory, ..) => {
      self.replaced[path[:]] = ()
      return
    }
    err => raise err
  }
  match kind {
    Directory if self.previous.contains(path) => {
      self.replaced[path[:]] = ()
      self.scan_directory(path, Subtree)
    }
    Directory => self.scan_directory(path, scope)
    Regular => {
      self.replaced[path[:]] = ()
      self.file_count += 1
      let record = self.read_file(path) catch {
        @os_error.OsError(NotFound | NotDirectory, ..) => None
        err => raise err
      }
      if record is Some(record) {
        self.found[path] = record
      }
    }
    _ => self.replaced[path[:]] = ()
  }
}

///|
async fn scan_directory_names(path : String) -> Array[String]? {
  let dir = @fs.opendir(path)
  defer dir.close()
  guard @fs.kind(path, follow_symlink=false) is Directory else { return None }
  let names = dir.read_all()
  names.sort()
  Some(names)
}

///|
async fn Scanner::resolve_event_alias(
  self : Scanner,
  relative : String,
) -> String? {
  let path = self.absolute(relative)
  try {
    guard @fs.kind(path, follow_symlink=false) is (Regular | Directory) else {
      return None
    }
    Some(@path.Path(@fs.realpath(path)).basename().to_owned())
  } catch {
    @os_error.OsError(NotFound | NotDirectory, ..) => None
    err => raise err
  }
}

///|
async fn Scanner::select_children(
  self : Scanner,
  path : String,
  names : Array[String],
  targets : Map[String, ScanScope],
) -> Map[String, ScanScope] {
  let missing = targets.copy()
  let selected = Map([])
  for name in names {
    if targets.get(name) is Some(scope) {
      selected[name] = scope
      missing.remove(name)
    }
  }
  for name, scope in missing {
    let child = join_relative(path, name)
    self.replaced[child[:]] = ()
    // An old spelling or short name can still resolve on Windows.
    if @async.platform is Windows &&
      self.resolve_event_alias(child) is Some(actual) &&
      names.contains(actual) &&
      !ignored_workspace_path(join_relative(path, actual)) {
      selected[actual] = if selected.contains(actual) { Subtree } else { scope }
    }
  }
  selected
}

///|
async fn Scanner::scan_directory(
  self : Scanner,
  path : String,
  scope : ScanScope,
) -> Unit {
  self.directories.push(path)
  let names = scan_directory_names(self.absolute(path)) catch {
    @os_error.OsError(NotFound | NotDirectory, ..) if path != "" => None
    err => raise err
  }
  guard names is Some(names) else {
    if path is "" {
      raise Failure("workspace root is no longer a directory: \{self.root}")
    }
    self.replaced[path[:]] = ()
    return
  }
  match scope {
    Subtree =>
      for name in names {
        let child = join_relative(path, name)
        if !ignored_workspace_path(child) {
          self.visit(child, Subtree)
        }
      }
    Selected(children) =>
      for name, scope in self.select_children(path, names, children) {
        let child = join_relative(path, name)
        if scope is Subtree {
          self.replaced[child[:]] = ()
        }
        self.visit(child, scope)
      }
  }
}

///|
async fn scan_workspace(
  root : String,
  previous : Map[String, FileRecord],
  events : Array[@fs.FsEvent]?,
) -> Scan {
  let scope = match events {
    None => Subtree
    Some(events) => event_scope(events)
  }
  if scope is Selected(children) && children.is_empty() {
    return { files: previous, scanned_directories: [], scanned_files: 0, }
  }
  let root = scan_root(root)
  let scanner = {
    root,
    previous,
    found: {},
    replaced: {},
    directories: [],
    buffer: FixedArray::make(65536, b'\x00'),
    file_count: 0,
  }
  guard @fs.kind(root, follow_symlink=false) is Directory else {
    raise Failure("workspace root is no longer a directory: \{root}")
  }
  scanner.scan_directory("", scope)
  if scope is Selected(_) {
    for path, file in previous {
      if !covered_by(scanner.replaced, path[:]) {
        scanner.found[path] = file
      }
    }
  }
  {
    files: scanner.found,
    scanned_directories: scanner.directories,
    scanned_files: scanner.file_count,
  }
}
