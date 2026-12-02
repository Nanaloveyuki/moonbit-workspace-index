///|
async fn main {
  match @env.args() {
    [_] => {
      let directory = @fs.tmpdir(prefix="workspace-index-example-")
      @async.with_task_group() <| group => {
        group.add_defer(() => @fs.remove(directory, recursive=true))
        run_demo(directory)
      }
    }
    [_, directory] => {
      @fs.mkdir(directory)
      run_demo(directory)
      println("workspace and outputs saved in \{directory}")
    }
    _ => raise Failure("usage: demo [NEW_DIRECTORY]")
  }
}

///|
async fn seed(root : String) -> Unit {
  for dir in ["app", "aux", "docs/guide", "docs/reference"] {
    @fs.mkdir("\{root}/\{dir}", recursive=true, allow_existing=true)
  }
  let files = [
    ("moon.work", "members = [\"./app\", \"./aux\"]\n"),
    ("app/moon.mod", "name = \"demo/app\"\n"),
    ("app/moon.pkg", ""),
    ("app/main.mbt", "pub fn answer() -> Int { 42 }\n"),
    ("aux/moon.mod", "name = \"demo/aux\"\n"),
    ("aux/moon.pkg.json", "{}\n"),
    ("aux/util.mbt", "pub fn identity(x : Int) -> Int { x }\n"),
    ("docs/guide/start.md", "# Start\nA short guide.\n"),
    ("docs/reference/api.md", "# API\nThe reference.\n"),
  ]
  for file in files {
    let (path, content) = file
    @fs.write_text("\{root}/\{path}", content)
  }
}

///|
async fn run_demo(directory : String) -> Unit {
  let root = "\{directory}/workspace"
  let state = "\{directory}/index"
  let inventory = "\{directory}/inventory"
  let site = "\{directory}/site"
  seed(root)
  let index = @index.Index::open(root, state_dir=state)
  defer index.close()
  let reader = @index.open_reader(state)
  assert_eq(@packages.sync(reader, inventory), ["app", "aux"])
  assert_eq(@markdown.sync(reader, root, site), [
    "docs/guide/start.md", "docs/reference/api.md",
  ])

  @fs.write_text("\{root}/docs/guide/start.md", "# Updated guide\nUse A & B.\n")
  let docs_update = @async.with_timeout(5000, () => index.poll())
  let docs_reader = @index.open_reader(state)
  let rebuilt = @markdown.sync(docs_reader, root, site)
  assert_eq(rebuilt, ["docs/guide/start.md"])
  assert_false(docs_update.scanned_directories.contains("docs/reference"))
  let guide = @fs.read_text("\{site}/pages/d-docs/d-guide/p-start.md.html")
  assert_true(guide.contains("<h1>Updated guide</h1>"))
  assert_true(guide.contains("A &amp; B."))
  println("Markdown edit \{describe_scan(docs_update)}")
  println("Markdown edit rebuilt \{rebuilt.join(", ")}")

  @fs.write_text(
    "\{root}/app/feature.mbt",
    "pub fn feature() -> Bool { true }\n",
  )
  let package_update = @async.with_timeout(5000, () => index.poll())
  let package_reader = @index.open_reader(state)
  let packages = @packages.sync(package_reader, inventory)
  assert_eq(packages, ["app"])
  assert_false(package_update.scanned_directories.contains("aux"))
  assert_eq(@markdown.sync(package_reader, root, site), [])
  assert_eq(@packages.sync(package_reader, inventory), [])
  println("MoonBit file creation \{describe_scan(package_update)}")
  println("MoonBit file creation updated \{packages.join(", ")}")
}

///|
fn describe_scan(update : @index.Update) -> String {
  let directories = update.scanned_directories.map(path => {
    if path == "" {
      "."
    } else {
      path
    }
  })
  "checked directories \{directories.join(", ")} and read \{update.scanned_files} file(s)"
}
