///|
fn Inventory::replay(
  self : Inventory,
  batches : Array[@index.Batch],
  cursor : @index.Cursor,
) -> (Inventory, Array[String]) {
  let source_edits : Map[String, Bool] = Map([])
  let mut layout_changed = false
  for path, present in final_membership(batches) {
    let changed = if present {
      self.paths.insert_and_check(path)
    } else {
      self.paths.remove_and_check(path)
    }
    if changed {
      if is_source(path) {
        source_edits[path] = present
      } else {
        layout_changed = true
      }
    }
  }
  let encoded = cursor.encode()
  if layout_changed {
    let packages = list_packages(self.paths)
    let changed = changed_packages(self.packages, packages)
    ({ ..self, cursor: encoded, packages, }, changed)
  } else {
    let changed = self.update_sources(source_edits)
    ({ ..self, cursor: encoded, }, changed)
  }
}

///|
fn final_membership(batches : Array[@index.Batch]) -> Map[String, Bool] {
  let membership = Map([])
  fn record(path : String, present : Bool) {
    if is_package_input(path) {
      membership[path] = present
    }
  }
  for batch in batches {
    for change in batch.changes {
      match change {
        Added(file) => record(file.path, true)
        Removed(path) => record(path, false)
        Modified(_) => ()
        Renamed(old~, new~) => {
          record(old, false)
          record(new.path, true)
        }
      }
    }
  }
  membership
}

///|
fn Inventory::update_sources(
  self : Inventory,
  edits : Map[String, Bool],
) -> Array[String] {
  let updated : Map[String, @set.Set[String]] = Map([])
  for path, present in edits {
    guard owning_package(path, self.paths, self.packages) is Some(name) else {
      continue
    }
    let files = match updated.get(name) {
      Some(files) => files
      None => {
        let files = @set.Set(self.packages[name])
        updated[name] = files
        files
      }
    }
    if present {
      files.insert(path)
    } else {
      files.remove(path)
    }
  }
  for name, files in updated {
    let sorted = files.to_array()
    sorted.sort()
    self.packages[name] = sorted
  }
  let changed = updated.keys().to_array()
  changed.sort()
  changed
}

///|
fn owning_package(
  source : String,
  paths : @set.Set[String],
  packages : Map[String, Array[String]],
) -> String? {
  for directory = @support.parent(source); ; directory = @support.parent(
          directory,
        ) {
    if packages.contains(directory) {
      break Some(directory)
    }
    if directory == "" ||
      paths.contains("\{directory}/moon.mod") ||
      paths.contains("\{directory}/moon.mod.json") {
      break None
    }
  }
}

///|
fn list_packages(paths : @set.Set[String]) -> Map[String, Array[String]] {
  let packages : Map[String, Array[String]] = Map([])
  for path in paths {
    if is_package_manifest(path) {
      packages[@support.parent(path)] = []
    }
  }
  for path in paths {
    if is_source(path) && owning_package(path, paths, packages) is Some(name) {
      packages[name].push(path)
    }
  }
  for files in packages.values() {
    files.sort()
  }
  packages
}

///|
fn changed_packages(
  previous : Map[String, Array[String]],
  current : Map[String, Array[String]],
) -> Array[String] {
  let changed = []
  for name, files in current {
    if previous.get(name) != Some(files) {
      changed.push(name)
    }
  }
  for name in previous.keys() {
    if !current.contains(name) {
      changed.push(name)
    }
  }
  changed.sort()
  changed
}

///|
fn is_package_input(path : String) -> Bool {
  is_source(path) ||
  is_package_manifest(path) ||
  has_basename(path, "moon.mod") ||
  has_basename(path, "moon.mod.json")
}

///|
fn is_source(path : String) -> Bool {
  path.has_suffix(".mbt") || path.has_suffix(".mbt.md")
}

///|
fn is_package_manifest(path : String) -> Bool {
  has_basename(path, "moon.pkg") || has_basename(path, "moon.pkg.json")
}

///|
fn has_basename(path : String, name : String) -> Bool {
  path == name || path.has_suffix("/\{name}")
}
