///|
#derive(ToJson, FromJson)
priv struct Inventory {
  cursor : String
  paths : @set.Set[String]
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
  let (inventory, changed) = match prior {
    Some(saved) =>
      match reader.changes_since(@index.Cursor::decode(saved.cursor)) {
        Changes(batches) => {
          guard batches.last() is Some(last) else { return [] }
          saved.replay(batches, last.cursor)
        }
        ResnapshotRequired =>
          inventory_from_snapshot(reader.snapshot(), saved.packages)
      }
    None => inventory_from_snapshot(reader.snapshot(), Map([]))
  }
  @support.write_atomic(checkpoint, @json.to_json(inventory).stringify())
  changed
}

///|
fn inventory_from_snapshot(
  snapshot : @index.Snapshot,
  previous : Map[String, Array[String]],
) -> (Inventory, Array[String]) {
  let paths = @set.from_iter(
    snapshot.files.iter().map(file => file.path).filter(is_package_input),
  )
  let packages = list_packages(paths)
  (
    { cursor: snapshot.cursor.encode(), paths, packages, },
    changed_packages(previous, packages),
  )
}
