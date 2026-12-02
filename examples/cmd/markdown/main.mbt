///|
async fn main {
  guard @env.args() is [_, root, state_dir, output_dir] else {
    raise Failure("usage: markdown WORKSPACE_ROOT INDEX_STATE_DIR OUTPUT_DIR")
  }
  for path in @pages.sync(state_dir, root, output_dir) {
    println("rebuilt \{path}")
  }
}
