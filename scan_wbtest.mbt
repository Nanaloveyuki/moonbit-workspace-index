///|
async test "targeted scanning hashes one file and preserves untouched branches" {
  let root = @fs.tmpdir(prefix="workspace-index-scan")
  defer @fs.remove(root, recursive=true)
  @fs.mkdir("\{root}/docs")
  @fs.mkdir("\{root}/src/deep", recursive=true)
  @fs.write_text("\{root}/docs/a.md", "one")
  @fs.write_text("\{root}/docs/b.md", "preserved")
  @fs.write_text("\{root}/src/deep/main.mbt", "preserved")
  let initial = scan_workspace(root, {}, None)
  @fs.write_text("\{root}/docs/a.md", "two")

  let incremental = scan_workspace(
    root,
    initial.files,
    Some([Modify("docs/a.md"), Modify("docs/a.md")]),
  )
  let full = scan_workspace(root, {}, None)
  assert_eq(incremental.scanned_directories, ["", "docs"])
  assert_eq(incremental.scanned_files, 1)
  assert_true(
    initial.files["docs/a.md"].fingerprint !=
    incremental.files["docs/a.md"].fingerprint,
  )
  assert_eq(incremental.files.length(), full.files.length())
  for path, expected in full.files {
    assert_eq(incremental.files.get(path), Some(expected))
  }
}

///|
async test "listed sibling additions and removals survive omitted notifications" {
  let root = @fs.tmpdir(prefix="workspace-index-sibling")
  defer @fs.remove(root, recursive=true)
  @fs.mkdir("\{root}/docs/stale", recursive=true)
  @fs.mkdir("\{root}/docs/keep")
  @fs.write_text("\{root}/docs/stale/old.md", "removed")
  @fs.write_text("\{root}/docs/keep/old.md", "unchanged")
  @fs.write_text("\{root}/docs/reported.md", "before")
  let initial = scan_workspace(root, {}, None)
  @fs.remove("\{root}/docs/stale", recursive=true)
  @fs.write_text("\{root}/docs/new.md", "unreported addition")
  @fs.write_text("\{root}/docs/reported.md", "after")

  let updated = scan_workspace(
    root,
    initial.files,
    Some([Modify("docs/reported.md")]),
  )
  let files = updated.files.values().to_array()
  files.sort_by((a, b) => a.path.lexical_compare(b.path))
  assert_eq(files, scan_disk_oracle(root))
  assert_eq(updated.scanned_directories, ["", "docs"])
  assert_eq(updated.scanned_files, 2)
}

///|
async test "directory moves and case changes reconcile using on disk spellings" {
  let root = @fs.tmpdir(prefix="workspace-index-move")
  defer @fs.remove(root, recursive=true)
  @fs.mkdir("\{root}/from/deep", recursive=true)
  @fs.mkdir("\{root}/to")
  @fs.mkdir("\{root}/.git")
  @fs.mkdir("\{root}/_build")
  @fs.write_text("\{root}/.git/ignored", "ignored")
  @fs.write_text("\{root}/_build/ignored", "ignored")
  @fs.write_text("\{root}/from/deep/名字.md", "text")
  @fs.write_text("\{root}/Case.md", "heading")
  @fs.symlink(target="\{root}/to", "\{root}/junction")
  let initial = scan_workspace(root, {}, None)
  assert_eq(initial.files.length(), 2)
  assert_false(initial.scanned_directories.contains("junction"))

  @fs.rename("\{root}/from", "\{root}/to/from")
  @fs.rename("\{root}/Case.md", "\{root}/temp.md")
  @fs.rename("\{root}/temp.md", "\{root}/case.md")
  let incremental = scan_workspace(
    root,
    initial.files,
    Some([
      Modify("from/deep/名字.md"),
      Remove("from"),
      Create("to/from"),
      Create("to/from/deep/名字.md"),
      Modify("junction/from/deep/名字.md"),
      Rename(old="Case.md", new="case.md"),
    ]),
  )
  let full = scan_workspace(root, {}, None)
  assert_eq(incremental.files.length(), 2)
  assert_true(incremental.files.contains("to/from/deep/名字.md"))
  assert_true(incremental.files.contains("case.md"))
  assert_eq(incremental.scanned_directories, [
    "", "to", "to/from", "to/from/deep",
  ])
  for path, expected in full.files {
    assert_eq(incremental.files.get(path), Some(expected))
  }
}

///|
async test "path spellings use native filesystem rules" {
  let root = @fs.tmpdir(prefix="workspace-index-spelling")
  defer @fs.remove(root, recursive=true)
  if @async.platform is Windows {
    let exact = @path.Path(scan_root(root)).join(Path("name.")).to_string()
    @fs.write_text(exact, "trailing dot")
    @fs.write_text("\{root}/name", "without dot")
    let initial = scan_workspace(root, {}, None)
    assert_eq(initial.files["name."].size, 12L)
    assert_eq(initial.files["name"].size, 11L)

    @fs.write_text("\{root}/name", "changed")
    let updated = scan_workspace(root, initial.files, Some([Modify("NAME")]))
    assert_eq(updated.scanned_files, 1)
    assert_eq(updated.files["name"].size, 7L)
    assert_eq(updated.files["name."], initial.files["name."])
  } else {
    @fs.write_text("\{root}/literal\\slash.md", "original")
    let initial = scan_workspace(root, {}, None)
    @fs.write_text("\{root}/literal\\slash.md", "changed")
    let updated = scan_workspace(
      root,
      initial.files,
      Some([Modify("literal\\slash.md")]),
    )
    assert_eq(updated.scanned_files, 1)
    assert_eq(updated.files["literal\\slash.md"].size, 7L)
  }
}
