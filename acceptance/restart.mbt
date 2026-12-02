///|
async fn wait_to_be_killed(
  root : String,
  state : String,
  ready : String,
) -> Unit {
  let writer = @index.Index::open(root, state_dir=state)
  // Leave a partial pending file to model termination halfway through a write.
  @fs.write_text("\{state}/index.pending", "{\"schema\":1,")
  @fs.write_text("\{ready}.tmp", writer.snapshot().cursor.encode())
  @fs.rename("\{ready}.tmp", ready)
  // Leave the watcher and writer open until the parent terminates this process.
  @async.sleep(30000)
  raise Failure("acceptance parent did not terminate child")
}

///|
async fn wait_for_child(
  child : @process.Process,
  ready : String,
) -> @index.Cursor {
  @async.with_timeout(15000, () => {
    for ;; {
      let encoded = @fs.read_text(ready) catch {
        @os_error.OsError(NotFound, ..) => {
          if child.try_wait() is Some(code) {
            raise Failure(
              "index child exited before readiness with code \{code}",
            )
          }
          @async.sleep(10)
          continue
        }
        err => raise err
      }
      break @index.Cursor::decode(encoded)
    }
  })
}

///|
async fn verify_restart(
  program : String,
  directory : String,
  root : String,
  state : String,
  start : @index.Snapshot,
  last : @index.Snapshot,
) -> Unit {
  @async.with_task_group(group => {
    let ready = "\{directory}/child.ready"
    let child = @process.spawn(
      group,
      program,
      ["--child", root, state, ready],
      cancel_handler=@process.hard_cancel(),
    )
    let old_cursor = wait_for_child(child, ready)
    assert_eq(old_cursor, last.cursor)
    assert_eq(@index.open_reader(state).snapshot(), last)

    // The child never polls. Its buffered notifications are lost at termination.
    @fs.write_text("\{root}/docs/deep/离线.md", "offline")
    @fs.remove("\{root}/src/renamed-a.mbt")
    @fs.write_text("\{root}/src/renamed-b.mbt", "offline modification")
    assert_eq(child.try_wait(), None)
    child.cancel()
    let code = @async.with_timeout(10000, () => child.wait())
    assert_eq(code, if @async.platform is Windows { 1 } else { -9 })
    assert_true(@fs.exists("\{state}/index.pending"))
    let disk_before_restart = @index.open_reader(state)
    assert_eq(disk_before_restart.snapshot(), last)

    let wanted = read_tree(root)
    let reopened = @index.Index::open(root, state_dir=state)
    defer reopened.close()
    assert_false(@fs.exists("\{state}/index.pending"))
    let recovered = reopened.snapshot()
    assert_eq(observe_files(recovered.files), wanted)
    assert_replays(last, recovered, reopened.changes_since(old_cursor))
    reopened.close()
    println(
      "Verified process termination, partial writes and replay of offline changes",
    )

    let compacted = @index.Index::open(root, state_dir=state, retain_batches=1)
    defer compacted.close()
    let compacted_disk = @index.open_reader(state)
    assert_eq(compacted_disk.snapshot(), recovered)
    assert_eq(compacted_disk.changes_since(start.cursor), ResnapshotRequired)
    assert_replays(last, recovered, compacted_disk.changes_since(old_cursor))
    compacted.close()

    let rebuilt = @index.Index::open(root, state_dir=state, rebuild=true)
    defer rebuilt.close()
    let rebuilt_disk = @index.open_reader(state)
    assert_eq(rebuilt_disk.snapshot(), rebuilt.snapshot())
    assert_eq(rebuilt_disk.changes_since(recovered.cursor), ResnapshotRequired)
    assert_eq(observe_files(rebuilt_disk.snapshot().files), wanted)
    println("Verified cursor expiry after retention and rebuild")
  })
}
