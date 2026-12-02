///|
async test "example consumers recover after pruning and retry failed Markdown work" {
  let directory = @fs.tmpdir(prefix="workspace-index-consumers-")
  @async.with_task_group() <| group => {
    group.add_defer(() => @fs.remove(directory, recursive=true))
    let root = "\{directory}/workspace"
    let state = "\{directory}/index"
    let inventory = "\{directory}/inventory"
    let site = "\{directory}/site"
    seed(root)
    let index = @index.Index::open(root, state_dir=state, retain_batches=0)
    defer index.close()
    let reader = @index.open_reader(state)
    assert_eq(@packages.sync(reader, inventory), ["app", "aux"])
    assert_eq(@markdown.sync(reader, root, site).length(), 2)
    let cursor_path = "\{site}/cursor"
    let previous = @fs.read_text(cursor_path)

    let guide_path = "\{root}/docs/guide/start.md"
    let reference_path = "\{root}/docs/reference/api.md"
    @fs.remove(guide_path)
    @fs.remove("\{root}/aux/moon.pkg.json")
    @fs.write_text(reference_path, "# Updated API\n")
    ignore(index.reconcile())
    let current = @index.open_reader(state)
    assert_eq(@packages.sync(current, inventory), ["aux"])

    @fs.remove(reference_path)
    let failed = try {
      ignore(@markdown.sync(current, root, site))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
    assert_eq(@fs.read_text(cursor_path), previous)

    @fs.write_text(reference_path, "# Updated API\n")
    assert_eq(@markdown.sync(current, root, site), ["docs/reference/api.md"])
    assert_false(@fs.exists("\{site}/pages/d-docs/d-guide/p-start.md.html"))
    assert_eq(@fs.read_text(cursor_path), current.snapshot().cursor.encode())
  }
}
