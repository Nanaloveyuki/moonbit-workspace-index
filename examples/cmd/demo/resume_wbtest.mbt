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
    assert_eq(@packages.sync(state, inventory), ["app", "shared"])
    assert_eq(@markdown.sync(state, root, site).length(), 2)
    let cursor_path = "\{site}/cursor"
    let previous = @fs.read_text(cursor_path)

    let guide_path = "\{root}/docs/guide/start.md"
    let reference_path = "\{root}/docs/reference/api.md"
    @fs.remove(guide_path)
    @fs.remove("\{root}/shared/moon.pkg.json")
    @fs.write_text(reference_path, "# Updated API\n")
    ignore(index.reconcile())
    let current = @index.open_reader(state)
    assert_eq(@packages.sync(state, inventory), ["shared"])

    @fs.remove(reference_path)
    let failed = try {
      ignore(@markdown.sync(state, root, site))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
    assert_eq(@fs.read_text(cursor_path), previous)

    @fs.write_text(reference_path, "# Updated API\n")
    assert_eq(@markdown.sync(state, root, site), ["docs/reference/api.md"])
    assert_false(@fs.exists("\{site}/pages/d-docs/d-guide/p-start.md.html"))
    assert_eq(@fs.read_text(cursor_path), current.snapshot().cursor.encode())
  }
}

///|
async test "example consumers acquire their checkpoint lock before reading the index" {
  let directory = @fs.tmpdir(prefix="workspace-index-locked-consumer-")
  defer @fs.remove(directory, recursive=true)
  let lock = @fs.open(
    "\{directory}/consumer.lock",
    mode=ReadWrite,
    create_mode=CreateNew,
  )
  defer lock.close()
  assert_true(lock.try_lock(Exclusive))
  let missing_state = "\{directory}/absent-index"
  let syncs : Array[async () -> Array[String]] = [
    () => @packages.sync(missing_state, directory),
    () => @markdown.sync(missing_state, directory, directory),
  ]
  for sync in syncs {
    let busy = try {
      ignore(sync())
      false
    } catch {
      Failure(message) => message.has_prefix("another example consumer")
      _ => false
    }
    assert_true(busy)
  }
}
