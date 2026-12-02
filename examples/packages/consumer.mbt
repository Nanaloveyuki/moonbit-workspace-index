///|
#derive(ToJson, FromJson)
priv struct Inventory {
  cursor : String
  paths : Array[String]
  packages : Map[String, Array[String]]
}

///|
/// Apply committed batches and save the package inventory with its cursor.
/// Return only the package directories whose file lists changed.
pub async fn sync(state_dir : String, client_dir : String) -> Array[String] {
  let lock = @support.lock_client(client_dir)
  defer lock.close()
  let reader = @index.open_reader(state_dir)
  let checkpoint = "\{client_dir}/inventory.json"
  let prior : Inventory? = match @support.read_optional(checkpoint) {
    Some(text) => Some(@json.from_json(@json.parse(text)))
    None => None
  }
  let snapshot = reader.snapshot()
  let paths = match prior {
    Some(saved) =>
      match reader.changes_since(@index.Cursor::decode(saved.cursor)) {
        Changes([]) => return []
        Changes(batches) => replay_paths(saved.paths, batches)
        ResnapshotRequired => snapshot_paths(snapshot)
      }
    None => snapshot_paths(snapshot)
  }
  let names = paths.to_array()
  names.sort()
  let packages = list_packages(names, paths)
  let previous = match prior {
    Some(saved) => saved.packages
    None => Map([])
  }
  let changed = []
  for name, files in packages {
    if previous.get(name) != Some(files) {
      changed.push(name)
    }
  }
  for name in previous.keys() {
    if !packages.contains(name) {
      changed.push(name)
    }
  }
  changed.sort()
  let inventory : Inventory = {
    cursor: snapshot.cursor.encode(),
    paths: names,
    packages,
  }
  @support.write_atomic(checkpoint, @json.to_json(inventory).stringify())
  changed
}

///|
fn snapshot_paths(snapshot : @index.Snapshot) -> @set.Set[String] {
  @set.from_iter(
    snapshot.files.iter().map(file => file.path).filter(is_package_input),
  )
}

///|
fn replay_paths(
  previous : Array[String],
  batches : Array[@index.Batch],
) -> @set.Set[String] {
  let paths = @set.Set(previous)
  fn add(path : String) {
    if is_package_input(path) {
      paths.insert(path)
    }
  }
  for batch in batches {
    for change in batch.changes {
      match change {
        Added(file) => add(file.path)
        Modified(_) => ()
        Removed(path) => paths.remove(path)
        Renamed(old~, new~) => {
          paths.remove(old)
          add(new.path)
        }
      }
    }
  }
  paths
}

///|
fn is_package_input(path : String) -> Bool {
  path.has_suffix(".mbt") ||
  path.has_suffix(".mbt.md") ||
  ["moon.pkg", "moon.pkg.json", "moon.mod", "moon.mod.json"].any(name => {
    has_basename(path, name)
  })
}

///|
fn has_basename(path : String, name : String) -> Bool {
  path == name || path.has_suffix("/\{name}")
}

///|
fn list_packages(
  names : Array[String],
  paths : @set.Set[String],
) -> Map[String, Array[String]] {
  let packages : Map[String, Array[String]] = Map([])
  for path in names {
    if has_basename(path, "moon.pkg") || has_basename(path, "moon.pkg.json") {
      packages[@support.parent(path)] = []
    }
  }
  for path in names {
    guard path.has_suffix(".mbt") || path.has_suffix(".mbt.md") else {
      continue
    }
    for directory = @support.parent(path); ; directory = @support.parent(
            directory,
          ) {
      if packages.get(directory) is Some(files) {
        files.push(path)
        break
      }
      if directory == "" ||
        paths.contains("\{directory}/moon.mod") ||
        paths.contains("\{directory}/moon.mod.json") {
        break
      }
    }
  }
  packages
}
