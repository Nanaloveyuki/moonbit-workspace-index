///|
async fn main {
  guard @env.args() is [_, root, state_dir, output_dir] else {
    raise Failure("usage: markdown WORKSPACE_ROOT INDEX_STATE_DIR OUTPUT_DIR")
  }
  let reader = @index.open_reader(state_dir)
  for path in @pages.sync(reader, root, output_dir) {
    println("rebuilt \{path}")
  }
}
