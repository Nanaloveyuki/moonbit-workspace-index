///|
#derive(Debug)
priv enum ScanCommand {
  Write(Int32, Int32)
  Replace(Int32, Int32)
  Delete(Int32)
  Move(Int32, Int32)
  RecreateTree(Int32)
  RenameCase
  TouchIgnored(Int32)
  DropSiblingEvents(Int32)
}

///|
fn scan_commands() -> @qc.Generator[ScanCommand] {
  let path = @qc.int_range(0, 4, inclusive=false)
  let payload = @qc.int_range(0, 16, inclusive=false)
  @qc.frequency([
    (5U, path.zip_with(payload, (path, data) => Write(path, data))),
    (3U, path.zip_with(payload, (path, data) => Replace(path, data))),
    (3U, path.map(path => Delete(path))),
    (
      3U,
      path.zip_with(@qc.int_range(1, 4, inclusive=false), (path, distance) => {
        Move(path, (path + distance) % 4)
      }),
    ),
    (2U, payload.map(data => RecreateTree(data))),
    (1U, @qc.pure(RenameCase)),
    (1U, payload.map(data => TouchIgnored(data))),
    (2U, payload.map(data => DropSiblingEvents(data))),
  ])
}

///|
let scan_trace_paths : ReadOnlyArray[String] = [
  "a.md", "docs/页.md", "docs/sibling.md", "src/main.mbt",
]

///|
async fn apply_scan_command(
  command : ScanCommand,
  base : String,
  root : String,
) -> Array[@fs.FsEvent] {
  match command {
    Write(slot, data) => {
      let path = scan_trace_paths[slot]
      @fs.write_text("\{root}/\{path}", "write \{data}")
      [Modify(path), Create(path)]
    }
    Replace(slot, data) => {
      let path = scan_trace_paths[slot]
      @fs.write_text("\{base}/pending", "atomic \{data}")
      @fs.rename("\{base}/pending", "\{root}/\{path}", replace=true)
      [Remove(path), Create(path)]
    }
    Delete(slot) => {
      let path = scan_trace_paths[slot]
      @fs.remove("\{root}/\{path}", allow_missing=true)
      [Remove(path)]
    }
    Move(from, to) => {
      let old = scan_trace_paths[from]
      let new = scan_trace_paths[to]
      if @fs.exists("\{root}/\{old}") {
        @fs.rename("\{root}/\{old}", "\{root}/\{new}", replace=true)
        [Rename(old~, new~)]
      } else {
        []
      }
    }
    RecreateTree(data) => {
      @fs.remove("\{root}/pack", recursive=true, allow_missing=true)
      @fs.mkdir("\{root}/pack/nested", recursive=true)
      @fs.write_text("\{root}/pack/nested/entry", "tree \{data}")
      if data % 2 == 0 {
        @fs.write_text("\{root}/pack/extra", "nested sibling")
      }
      [Create("pack/nested/entry"), Remove("pack"), Create("pack")]
    }
    RenameCase => {
      let (old, new) = if @fs.readdir(root).contains("Case.md") {
        ("Case.md", "case.md")
      } else {
        ("case.md", "Case.md")
      }
      @fs.rename("\{root}/\{old}", "\{base}/pending")
      @fs.rename("\{base}/pending", "\{root}/\{new}")
      [Rename(old~, new~)]
    }
    TouchIgnored(data) => {
      @fs.write_text("\{root}/.git/ignored", "ignored \{data}")
      [Modify(".git/ignored")]
    }
    DropSiblingEvents(data) => {
      let (add, remove) = if data % 2 == 0 {
        ("left", "right")
      } else {
        ("right", "left")
      }
      let new_sibling = "\{root}/docs/\{add}"
      if !@fs.exists(new_sibling) {
        @fs.write_text(new_sibling, "new sibling")
      }
      @fs.remove("\{root}/docs/\{remove}", allow_missing=true)
      @fs.write_text("\{root}/docs/页.md", "observed \{data}")
      [Modify("docs/页.md")]
    }
  }
}

///|
async fn scan_disk_oracle(root : String) -> Array[FileRecord] {
  let result = []
  async fn walk(dir : String, prefix : String) -> Unit {
    for name in @fs.readdir(dir) {
      if prefix is "" && name is (".git" | "_build") {
        continue
      }
      let relative = prefix + name
      let absolute = "\{dir}/\{name}"
      match @fs.kind(absolute, follow_symlink=false) {
        Directory => walk(absolute, "\{relative}/")
        Regular => {
          let contents = @fs.read_binary(absolute)
          let changed = @fs.ctime(absolute)
          let modified = @fs.mtime(absolute)
          let fingerprint = contents
            .iter()
            .fold(
              (hash, byte) => (hash ^ byte.to_uint64()) * 1099511628211UL,
              init=14695981039346656037UL,
            )
          result.push({
            path: relative,
            size: contents.length().to_int64(),
            modified_sec: modified.sec(),
            modified_ns: modified.subsec_nanos(),
            changed_sec: changed.sec(),
            changed_ns: changed.subsec_nanos(),
            fingerprint: fingerprint.to_string(radix=16),
          })
        }
        _ => ()
      }
    }
  }
  walk(root, "")
  result.sort_by((a, b) => a.path.lexical_compare(b.path))
  result
}

///|
async fn replay_scan_trace(commands : Array[ScanCommand]) -> (Int32, String)? {
  let base = @fs.tmpdir(prefix="workspace-index-trace")
  defer @fs.remove(base, recursive=true)
  let root = "\{base}/workspace"
  for dir in ["docs", "src", ".git"] {
    @fs.mkdir("\{root}/\{dir}", recursive=true)
  }
  @fs.write_text("\{root}/Case.md", "initial casing")
  let mut files = scan_workspace(root, {}, None).files
  for step, command in commands {
    let events = apply_scan_command(command, base, root)
    files = scan_workspace(root, files, Some(events)).files
    let actual = files.values().to_array()
    actual.sort_by((a, b) => a.path.lexical_compare(b.path))
    let expected = scan_disk_oracle(root)
    if actual != expected {
      return Some((step, "expected \{Repr(expected)}\nactual \{Repr(actual)}"))
    }
  }
  None
}

///|
async test "generated incremental scans agree with an independent disk oracle" {
  // QuickCheck samples the inputs. Filesystem effects need an async replay runner.
  let seed = 0x5ca91201UL
  for case in 0..<16 {
    let case_seed = seed + case.to_uint64()
    let commands = scan_commands()
      .array_with_size(12 + case % 9)
      .sample(seed=case_seed)
    if replay_scan_trace(commands) is Some((step, first_diff)) {
      let mut trace = commands[:step + 1].to_owned()
      let mut index = 0
      let mut diff = first_diff
      // Only a disk-oracle mismatch can survive reduction, never a failed operation.
      for _ in 0..<12 {
        guard index < trace.length() else { break }
        let shorter = trace[:index].to_owned()
        shorter.append(trace[index + 1:])
        if replay_scan_trace(shorter) is Some((step, mismatch)) {
          trace = shorter[:step + 1].to_owned()
          index = 0
          diff = mismatch
        } else {
          index += 1
        }
      }
      fail(
        "scan input seed \{case_seed}, first mismatch at step \{step}, reduced trace \{Repr(trace)}\n\{diff}",
      )
    }
  }
}
