import MemoCore

func checkMarkdownFile() {
  let file = """
    - [ ] untitled one
    - [x] untitled two
      second line

      after a blank line
    ## Work
    - [ ] ship it
    ## Empty

    ## Home

    - [x] 買い物
      牛乳と卵

    """
  let parsed = MarkdownFile.parse(file)
  expectEqual(
    snapshot(parsed),
    snapshot(Board(sections: [
      section(nil, note("untitled one"), note("untitled two\nsecond line\n\nafter a blank line", done: true)),
      section("Work", note("ship it")),
      section("Empty"),
      section("Home", note("買い物\n牛乳と卵", done: true)),
    ])),
    "parse reads sections, done marks, continuation lines and blank lines inside a note")

  expectEqual(
    snapshot(MarkdownFile.parse("- [ ] last\n  line")),
    "(untitled)\n  [ ] last⏎line",
    "a file with no trailing newline keeps its last note")
  expectEqual(
    snapshot(MarkdownFile.parse("## Only")),
    "(untitled)\n## Only",
    "a file that starts with a heading still has an untitled leading section")
  expectEqual(
    snapshot(MarkdownFile.parse("- [ ] a\r\n  b\r\n\r\n## S\r\n- [x] c\r\n")),
    "(untitled)\n  [ ] a⏎b\n## S\n  [x] c",
    "CRLF files parse like LF files")
  expectEqual(
    snapshot(MarkdownFile.parse("\u{FEFF}## S\n- [ ] a\n")),
    "(untitled)\n## S\n  [ ] a",
    "a byte order mark does not hide the first heading")
  expectEqual(
    snapshot(MarkdownFile.parse("- [X] upper\n- [ ]\n- [x]\n")),
    "(untitled)\n  [x] upper\n  [ ] \n  [x] ",
    "capital X and bare checkbox lines parse")
  expectEqual(
    snapshot(MarkdownFile.parse("##   Padded title  \n- [ ] a")),
    "(untitled)\n## Padded title\n  [ ] a",
    "heading whitespace is trimmed")
  expectEqual(
    snapshot(MarkdownFile.parse("- [ ] a\n\n\n\n- [ ] b\n\n## S\n\n\n- [ ] c")),
    "(untitled)\n  [ ] a\n  [ ] b\n## S\n  [ ] c",
    "blank lines between notes and headings belong to no note")

  expectEqual(
    snapshot(MarkdownFile.parse("- buy milk\nsome loose line\n\nanother paragraph\n## S\n  indented first\n")),
    "(untitled)\n  [ ] buy milk⏎some loose line\n  [ ] another paragraph\n## S\n  [ ]   indented first",
    "hand-written lines are kept as notes instead of being dropped")
  expectEqual(
    MarkdownFile.serialize(MarkdownFile.parse("- [ ] a   \n\n\n- [ ] b\n")),
    "- [ ] a   \n- [ ] b\n",
    "trailing spaces on a line are preserved and stray blank lines are normalized")
}
