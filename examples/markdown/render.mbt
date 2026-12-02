///|
fn render(markdown : String) -> String {
  let output = StringBuilder()
  output.write_string(
    "<!doctype html>\n<html><head><meta charset=\"utf-8\"></head><body>\n",
  )
  for source in markdown.split("\n") {
    let line = source.trim()
    if line == "" {
      continue
    }
    match heading(line) {
      Some((level, title)) =>
        output.write_string("<h\{level}>\{escape(title)}</h\{level}>\n")
      None => output.write_string("<p>\{escape(line)}</p>\n")
    }
  }
  output.write_string("</body></html>\n")
  output.to_string()
}

///|
fn heading(line : StringView) -> (Int32, StringView)? {
  guard line.find(" ") is Some(space) && space >= 1 && space <= 6 else {
    return None
  }
  let marker = line[:space]
  guard marker.iter().all(character => character == '#') else { return None }
  Some((space, line[space + 1:]))
}

///|
fn escape(text : StringView) -> String {
  text
  .to_owned()
  .replace(old="&", new="&amp;")
  .replace(old="<", new="&lt;")
  .replace(old=">", new="&gt;")
}
