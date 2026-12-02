///|
async fn main {
  guard @env.args() is [_, state_dir, output_dir] else {
    raise Failure("usage: packages INDEX_STATE_DIR OUTPUT_DIR")
  }
  for package_dir in @inventory.sync(state_dir, output_dir) {
    let name = if package_dir == "" { "." } else { package_dir }
    println("updated package \{name}")
  }
}
