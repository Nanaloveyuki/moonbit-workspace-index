///|
/// Rebuild only affected Markdown pages and return their source paths.
pub async fn sync(
  state_dir : String,
  root : String,
  client_dir : String,
) -> Array[String] {
  let lock = @support.lock_client(client_dir)
  defer lock.close()
  let reader = @index.open_reader(state_dir)
  let cursor_file = "\{client_dir}/cursor"
  let snapshot = reader.snapshot()
  let sources = @set.from_iter(
    snapshot.files.iter().map(file => file.path).filter(is_markdown),
  )
  let destination = "\{client_dir}/pages"
  let changed = match @support.read_optional(cursor_file) {
    Some(saved) =>
      match reader.changes_since(@index.Cursor::decode(saved)) {
        Changes([]) => return []
        Changes(batches) => {
          let paths = @support.changed_paths(batches).filter(is_markdown)
          for path in paths {
            if !sources.contains(path) {
              @fs.remove(page_path(destination, path), allow_missing=true)
            }
          }
          paths.intersection(sources)
        }
        ResnapshotRequired => {
          prune_pages(destination, sources)
          sources
        }
      }
    None => {
      prune_pages(destination, sources)
      sources
    }
  }
  let rebuilt = changed.to_array()
  rebuilt.sort()
  for path in rebuilt {
    let output = page_path(destination, path)
    let html = render(@fs.read_text("\{root}/\{path}"))
    @fs.mkdir(@support.parent(output), recursive=true, allow_existing=true)
    @support.write_atomic(output, html)
  }
  @support.write_atomic(cursor_file, snapshot.cursor.encode())
  rebuilt
}

///|
fn is_markdown(path : String) -> Bool {
  path.has_suffix(".md")
}

///|
/// Prefix directories and files separately so a source directory cannot shadow a page.
fn page_path(destination : String, source : String) -> String {
  let components = source.split("/").to_array()
  let last = components.length() - 1
  let parent = for directory = destination, i = 0; i < last; i = i + 1 {
    continue "\{directory}/d-\{components[i]}", i + 1
  } nobreak {
    directory
  }
  "\{parent}/p-\{components[last]}.html"
}

///|
async fn prune_pages(destination : String, sources : @set.Set[String]) -> Unit {
  let live = @set.from_iter(
    sources.iter().map(path => page_path(destination, path)),
  )
  @fs.mkdir(destination, recursive=true, allow_existing=true)
  @fs.walk(destination, (directory, files) => {
    for file in files {
      let path = "\{directory}/\{file}"
      if file.has_prefix("p-") &&
        file.has_suffix(".md.html") &&
        !live.contains(path) {
        @fs.remove(path, allow_missing=true)
      }
    }
  })
}
