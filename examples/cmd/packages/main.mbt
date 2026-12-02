///|
async fn main {
  guard @env.args() is [_, state_dir, output_dir] else {
    raise Failure("usage: packages INDEX_STATE_DIR OUTPUT_DIR")
  }
  let reader = @index.open_reader(state_dir)
  for package_dir in @inventory.sync(reader, output_dir) {
    let name = if package_dir == "" { "." } else { package_dir }
    println("updated package \{name}")
  }
}
