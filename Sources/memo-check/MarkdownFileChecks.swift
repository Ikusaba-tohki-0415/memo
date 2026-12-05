import MemoCore

private func roundTrips(_ board: Board, _ label: String) {
  let reparsed = MarkdownFile.parse(MarkdownFile.serialize(board))
  expectEqual(snapshot(reparsed), snapshot(board), "round trip keeps \(label)")
  check(invariantHolds(reparsed), "round trip keeps the board invariant for \(label)")
  expectEqual(
    MarkdownFile.serialize(reparsed), MarkdownFile.serialize(board),
    "serializing the reparsed board reproduces the same file for \(label)")
}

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
  check(Set(parsed.allNotes.map(\.id)).count == parsed.allNotes.count, "every parsed note gets its own id")
  check(parsed.sections[0].id != MarkdownFile.parse(file).sections[0].id, "ids are fresh on every parse")

  let board = Board(sections: [
    section(nil, note("a"), note("b", done: true)),
    section("Work", note("line one\nline two\n\nline four"), note("single")),
    section("Empty"),
    section("日本語", note("日本語のメモ\n二行目", done: true)),
  ])
  expectEqual(
    MarkdownFile.serialize(board),
    """
    - [ ] a
    - [x] b

    ## Work
    - [ ] line one
      line two

      line four
    - [ ] single

    ## Empty

    ## 日本語
    - [x] 日本語のメモ
      二行目

    """,
    "serialize writes the documented layout with a trailing newline")

  roundTrips(board, "a board with every feature")
  roundTrips(Board(sections: [section(nil, note("a\n\n\nb"))]), "two blank lines inside a note")
  roundTrips(Board(sections: [section(nil, note("a\n  indented\n\ttabbed"))]), "indented continuation lines")
  roundTrips(
    Board(sections: [section(nil, note("intro\n- [ ] looks like a note\n## looks like a heading\n- bullet"))]),
    "note text that looks like file syntax")
  roundTrips(Board(sections: [section(nil), section("Only heading")]), "an empty untitled section before a heading")
  roundTrips(Board(sections: [section(nil, note("")), section("S", note("", done: true))]), "empty notes")
  roundTrips(Board(sections: [section(nil, note("\nstarts with a blank line"))]), "a leading blank line in a note")
  roundTrips(Board(sections: [section(nil, note("# not a section\n#tag"))]), "hash lines inside a note")
  roundTrips(Board(), "the empty board")

  expectEqual(MarkdownFile.serialize(Board()), "", "an empty board serializes to an empty file")
  expectEqual(snapshot(MarkdownFile.parse("")), "(untitled)", "an empty file parses to one untitled empty section")
  expectEqual(snapshot(MarkdownFile.parse("\n\n  \n")), "(untitled)", "a blank file parses to one untitled empty section")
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
  expectEqual(
    snapshot(MarkdownFile.parse(MarkdownFile.serialize(Board(sections: [section(nil, note("trailing\n\n"))])))),
    "(untitled)\n  [ ] trailing",
    "blank lines at the end of a note are not kept")
}
