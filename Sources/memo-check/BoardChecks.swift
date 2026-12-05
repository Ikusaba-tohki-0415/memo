import Foundation
import MemoCore

private func compact(_ board: Board) -> String {
  board.sections.map { section in
    let notes = section.notes.map { $0.text.replacingOccurrences(of: "\n", with: "⏎") + ($0.isDone ? "✓" : "") }
    return (section.title ?? "·") + ":" + notes.map { " " + $0 }.joined()
  }.joined(separator: " / ")
}

private func sample() -> Board {
  var board = Board()
  board.add("u1")
  board.toggleDone([board.add("u2")])
  let work = board.addSection("Work")
  for text in ["w1", "w2", "w3"] { board.add(text, to: work) }
  let home = board.addSection("Home")
  for text in ["h1", "h2"] { board.add(text, to: home) }
  board.addSection("Archive")
  return board
}

private func id(_ board: Board, _ text: String) -> NoteID {
  guard let found = board.allNotes.first(where: { $0.text == text }) else { preconditionFailure("no note \(text)") }
  return found.id
}

private func ids(_ board: Board, _ texts: String...) -> Set<NoteID> { Set(texts.map { id(board, $0) }) }

private func sid(_ board: Board, _ title: String) -> SectionID {
  guard let found = board.sections.first(where: { $0.title == title }) else { preconditionFailure("no section \(title)") }
  return found.id
}

func checkBoard() {
  checkBoardBasics()
  checkToggleDeleteMerge()
  checkMoveReorder()
  checkPlacedMoves()
  checkSections()
  checkFilter()
  checkComposerHeading()
  checkCopy()
  checkInvariantUnderRandomEdits()
}

private func checkBoardBasics() {
  let board = sample()
  expectEqual(compact(board), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive:", "sample board is built through the public operations")
  check(invariantHolds(Board()), "an empty board has one untitled section")
  expectEqual(Board().sections.count, 1, "an empty board has exactly one section")
  expectEqual(board.note(id(board, "w2"))?.text, "w2", "note(id) finds a note")
  check(board.note(NoteID()) == nil, "note(id) is nil for an unknown id")
  expectEqual(board.section(of: id(board, "h1")), sid(board, "Home"), "section(of:) names the owning section")
  check(board.section(of: NoteID()) == nil, "section(of:) is nil for an unknown id")

  var added = board
  let a = added.add("tail")
  expectEqual(compact(added), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive: tail", "add without a section appends to the last section")
  expectEqual(added.note(a)?.text, "tail", "add returns the id of the new note")
  check(added.note(a)?.isDone == false, "a new note is not done")

  added = board
  added.add("mid", to: sid(board, "Work"))
  expectEqual(compact(added), "·: u1 u2✓ / Work: w1 w2 w3 mid / Home: h1 h2 / Archive:", "add to a section appends to its end")

  added = board
  added.add("front", to: board.sections[0].id)
  expectEqual(compact(added), "·: u1 u2✓ front / Work: w1 w2 w3 / Home: h1 h2 / Archive:", "add to the untitled section works")

  added = board
  added.add("lost", to: SectionID())
  expectEqual(compact(added), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive: lost", "add to an unknown section falls back to the last section")

  var single = Board()
  single.add("only")
  expectEqual(compact(single), "·: only", "add on an empty board fills the untitled section")

  var edited = board
  edited.setText("W2\nsecond line", of: id(board, "w2"))
  expectEqual(compact(edited), "·: u1 u2✓ / Work: w1 W2⏎second line w3 / Home: h1 h2 / Archive:", "setText replaces the text in place")
  edited = board
  edited.setText("x", of: NoteID())
  expectEqual(edited, board, "setText on an unknown id changes nothing")
}

private func checkToggleDeleteMerge() {
  let board = sample()

  var toggled = board
  toggled.toggleDone(ids(board, "w1"))
  expectEqual(compact(toggled), "·: u1 u2✓ / Work: w1✓ w2 w3 / Home: h1 h2 / Archive:", "toggleDone checks off one note")
  toggled.toggleDone(ids(board, "w1"))
  expectEqual(toggled, board, "toggleDone twice restores the note")

  toggled.toggleDone(ids(board, "u1", "u2", "h2"))
  expectEqual(compact(toggled), "·: u1✓ u2✓ / Work: w1 w2 w3 / Home: h1 h2✓ / Archive:", "toggleDone on a mixed selection checks every note")
  toggled.toggleDone(ids(board, "u1", "u2", "h2"))
  expectEqual(compact(toggled), "·: u1 u2 / Work: w1 w2 w3 / Home: h1 h2 / Archive:", "toggleDone on a fully done selection unchecks every note")

  toggled = board
  toggled.toggleDone([])
  toggled.toggleDone([NoteID()])
  expectEqual(toggled, board, "toggleDone with no or unknown ids changes nothing")

  var finished = board
  finished.toggleDone(ids(board, "w1", "h2"))
  expectEqual(finished.doneIDs, ids(board, "u2", "w1", "h2"), "doneIDs holds the done notes of every section")
  finished.delete(finished.doneIDs)
  expectEqual(compact(finished), "·: u1 / Work: w2 w3 / Home: h1 / Archive:", "deleting doneIDs removes every done note and keeps the rest in order")
  expectEqual(finished.doneIDs, [], "no done notes are left after deleting them")

  var deleted = board
  deleted.delete(ids(board, "u2", "w3", "h1"))
  expectEqual(compact(deleted), "·: u1 / Work: w1 w2 / Home: h2 / Archive:", "delete removes notes across sections and keeps the sections")
  deleted.delete(ids(board, "u1", "w1", "w2", "h2"))
  expectEqual(compact(deleted), "·: / Work: / Home: / Archive:", "deleting every note leaves empty sections")
  deleted = board
  deleted.delete([NoteID()])
  expectEqual(deleted, board, "delete of an unknown id changes nothing")

  var merged = board
  let survivor = merged.merge(ids(board, "h1", "w1", "u2"))
  expectEqual(survivor, id(board, "u2"), "merge returns the first note in display order, not set order")
  expectEqual(compact(merged), "·: u1 u2⏎⏎w1⏎⏎h1✓ / Work: w2 w3 / Home: h2 / Archive:", "merge joins texts in display order across sections with blank lines")
  check(merged.note(id(board, "u2"))?.isDone == true, "the survivor keeps its own done mark")
  expectEqual(merged.section(of: id(board, "u2")), board.sections[0].id, "the survivor stays in its own section")

  merged = board
  merged.merge(ids(board, "w3", "w1"))
  expectEqual(compact(merged), "·: u1 u2✓ / Work: w1⏎⏎w3 w2 / Home: h1 h2 / Archive:", "merge inside one section keeps the survivor's position")

  merged = board
  expectEqual(merged.merge(ids(board, "h2")), id(board, "h2"), "merging one note returns it")
  expectEqual(merged, board, "merging one note changes nothing")
  expectEqual(merged.merge([]), nil, "merging nothing returns nil")
  expectEqual(merged.merge([NoteID()]), nil, "merging only unknown ids returns nil")
  expectEqual(merged, board, "merging nothing changes nothing")
  merged.merge(ids(board, "w1", "w2").union([NoteID()]))
  expectEqual(compact(merged), "·: u1 u2✓ / Work: w1⏎⏎w2 w3 / Home: h1 h2 / Archive:", "merge ignores unknown ids")

  // A note that ends inside a code fence it never closed, merged with a picture's note: the picture stays a picture.
  var fenced = Board(sections: [Section(title: "Work")])
  let section = fenced.sections[0].id
  let code = fenced.add("a snippet\n\n```\nlet x = 1", to: section)
  let picture = fenced.add("![](attachments/shot.png)", to: section)
  fenced.merge([code, picture])
  let mergedText = fenced.note(code)?.text ?? ""
  expectEqual(Attachments.split(mergedText).attachments.map(\.name), ["shot.png"], "merging after an unclosed code fence keeps the next note's picture an attachment")
  check(mergedText.hasPrefix("a snippet\n\n```\nlet x = 1"), "and keeps the code as it was")
}

private func checkMoveReorder() {
  let board = sample()

  var moved = board
  moved.move(ids(board, "h2", "w1"), to: sid(board, "Archive"))
  expectEqual(compact(moved), "·: u1 u2✓ / Work: w2 w3 / Home: h1 / Archive: w1 h2", "move appends to the target in display order, not set order")
  check(moved.note(id(board, "w1")) != nil, "a moved note keeps its id")

  moved = board
  moved.move(ids(board, "h1", "w3", "u2"), to: sid(board, "Work"))
  expectEqual(compact(moved), "·: u1 / Work: w1 w2 w3 u2✓ h1 / Home: h2 / Archive:", "notes already in the target keep their place and the rest follow in display order")

  moved = board
  moved.move(ids(board, "w3", "w1"), to: sid(board, "Work"))
  expectEqual(moved, board, "moving notes into the section they are already in changes nothing")

  moved = board
  moved.move(ids(board, "w2", "h1"), to: board.sections[0].id)
  expectEqual(compact(moved), "·: u1 u2✓ w2 h1 / Work: w1 w3 / Home: h2 / Archive:", "move into the untitled section works")

  moved = board
  moved.move(ids(board, "w1"), to: SectionID())
  moved.move([], to: sid(board, "Home"))
  moved.move([NoteID()], to: sid(board, "Home"))
  expectEqual(moved, board, "move to an unknown section, or of nothing, changes nothing")

  var reordered = board
  reordered.reorder(id(board, "w3"), to: 0)
  expectEqual(compact(reordered), "·: u1 u2✓ / Work: w3 w1 w2 / Home: h1 h2 / Archive:", "reorder to the front")
  reordered = board
  reordered.reorder(id(board, "w1"), to: 2)
  expectEqual(compact(reordered), "·: u1 u2✓ / Work: w2 w3 w1 / Home: h1 h2 / Archive:", "reorder to the last index")
  reordered = board
  reordered.reorder(id(board, "w1"), to: 1)
  expectEqual(compact(reordered), "·: u1 u2✓ / Work: w2 w1 w3 / Home: h1 h2 / Archive:", "reorder to a middle index is the note's final index")
  reordered.reorder(id(board, "w1"), to: 99)
  expectEqual(compact(reordered), "·: u1 u2✓ / Work: w2 w3 w1 / Home: h1 h2 / Archive:", "reorder past the end clamps to the end")
  reordered.reorder(id(board, "w1"), to: -4)
  expectEqual(compact(reordered), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive:", "reorder below zero clamps to the front")
  reordered.reorder(id(board, "w2"), to: 1)
  expectEqual(reordered, board, "reorder to the current index changes nothing")
  reordered.reorder(NoteID(), to: 0)
  expectEqual(reordered, board, "reorder of an unknown id changes nothing")
  reordered.reorder(id(board, "h2"), to: 0)
  expectEqual(compact(reordered), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h2 h1 / Archive:", "reorder only touches the note's own section")
}

private func checkPlacedMoves() {
  let board = sample()
  let work = sid(board, "Work")

  func moved(_ texts: [String], _ placement: (Board) -> Placement) -> (board: Board, summary: String) {
    var result = board
    result.move(Set(texts.map { id(board, $0) }), to: placement(board))
    return (result, compact(result))
  }

  expectEqual(moved(["w3"]) { .before(id($0, "w1")) }.summary, "·: u1 u2✓ / Work: w3 w1 w2 / Home: h1 h2 / Archive:", "dropping a note before an earlier one in its section moves it up")
  expectEqual(moved(["w1"]) { .before(id($0, "w3")) }.summary, "·: u1 u2✓ / Work: w2 w1 w3 / Home: h1 h2 / Archive:", "dropping a note before a later one in its section moves it down to just above that note")
  expectEqual(moved(["w1"]) { .before(id($0, "w2")) }.board, board, "dropping a note before the one that follows it changes nothing")
  expectEqual(moved(["w2"]) { .before(id($0, "w2")) }.board, board, "dropping a note before itself changes nothing")
  expectEqual(moved(["w1"]) { _ in .end(of: work) }.summary, "·: u1 u2✓ / Work: w2 w3 w1 / Home: h1 h2 / Archive:", "dropping a note at the end of its own section moves it to the end")
  expectEqual(moved(["w3"]) { _ in .end(of: work) }.board, board, "dropping the last note at the end of its section changes nothing")

  expectEqual(moved(["w2"]) { .before(id($0, "h1")) }.summary, "·: u1 u2✓ / Work: w1 w3 / Home: w2 h1 h2 / Archive:", "dropping before a note in another section moves the note into that section")
  expectEqual(moved(["w2"]) { .before(id($0, "h2")) }.summary, "·: u1 u2✓ / Work: w1 w3 / Home: h1 w2 h2 / Archive:", "dropping before a middle note slots the note in between")
  expectEqual(moved(["w2"]) { .before(id($0, "u1")) }.summary, "·: w2 u1 u2✓ / Work: w1 w3 / Home: h1 h2 / Archive:", "dropping before the first note puts the note first in the untitled section")
  expectEqual(moved(["u1"]) { .end(of: sid($0, "Archive")) }.summary, "·: u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive: u1", "dropping at the end of an empty section fills it")
  expectEqual(moved(["h1"]) { .end(of: $0.sections[0].id) }.summary, "·: u1 u2✓ h1 / Work: w1 w2 w3 / Home: h2 / Archive:", "dropping at the end of the untitled section appends there")

  expectEqual(moved(["h2", "w1"]) { .before(id($0, "u2")) }.summary, "·: u1 w1 h2 u2✓ / Work: w2 w3 / Home: h1 / Archive:", "several notes from different sections land together, in display order, before the anchor")
  expectEqual(moved(["w3", "w1"]) { .before(id($0, "w2")) }.summary, "·: u1 u2✓ / Work: w1 w3 w2 / Home: h1 h2 / Archive:", "a selection straddling the anchor gathers on its near side in display order")
  expectEqual(moved(["w1", "h2"]) { _ in .end(of: work) }.summary, "·: u1 u2✓ / Work: w2 w3 w1 h2 / Home: h1 / Archive:", "several notes dropped at the end of a section follow its last note, including ones already in it")
  expectEqual(moved(["w2", "w3"]) { .before(id($0, "w2")) }.board, board, "dropping a selection before its own first note changes nothing")
  expectEqual(moved(["w1", "w2"]) { .before(id($0, "w2")) }.board, board, "dropping a selection before one of its own notes changes nothing")
  expectEqual(moved(["w2", "h1"]) { .before(id($0, "w2")) }.summary, "·: u1 u2✓ / Work: w1 w2 h1 w3 / Home: h2 / Archive:", "dropping a selection before one of its own notes lands it before the next note that stays")
  expectEqual(moved(["w2", "w3"]) { .before(id($0, "w3")) }.board, board, "dropping a selection before its own last note changes nothing")
  expectEqual(moved(["w1", "w2", "w3"]) { .before(id($0, "w1")) }.summary, "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive:", "dropping a whole section's notes before its first note changes nothing")

  let withDone = moved(["u2"]) { .before(id($0, "w1")) }.board
  check(withDone.note(id(board, "u2"))?.isDone == true, "a moved note keeps its done mark")
  expectEqual(withDone.section(of: id(board, "u2")), work, "a moved note belongs to the anchor's section")
  expectEqual(withDone.note(id(board, "u2"))?.text, "u2", "a moved note keeps its id and text")

  var unchanged = board
  unchanged.move([], to: .before(id(board, "w1")))
  unchanged.move([], to: .end(of: work))
  unchanged.move([NoteID()], to: .before(id(board, "w1")))
  unchanged.move(ids(board, "w1"), to: .before(NoteID()))
  unchanged.move(ids(board, "w1"), to: .end(of: SectionID()))
  expectEqual(unchanged, board, "moving nothing, to an unknown note, or to an unknown section changes nothing")
  unchanged.move(ids(board, "w1").union([NoteID()]), to: .end(of: sid(board, "Archive")))
  expectEqual(compact(unchanged), "·: u1 u2✓ / Work: w2 w3 / Home: h1 h2 / Archive: w1", "unknown ids in a moved set are ignored")

  let below = { (text: String, sections: [Section]) in Placement.after(id(board, text), in: sections) }
  expectEqual(below("w1", board.sections), .before(id(board, "w2")), "the slot below a note is before the next note in its section")
  expectEqual(below("w3", board.sections), .end(of: work), "the slot below a section's last note is the section's end")
  expectEqual(below("h2", board.sections), .end(of: sid(board, "Home")), "the slot below the last note of another section is that section's end")
  var shown = board.sections
  shown[0].notes.removeAll(where: \.isDone)
  expectEqual(below("u1", shown), .end(of: board.sections[0].id), "a hidden note is skipped when finding the slot below")
  check(below("u2", shown) == nil, "a note that is not shown has no slot below it")
  check(Placement.after(NoteID(), in: board.sections) == nil, "an unknown note has no slot below it")
  expectEqual(moved(["w3"]) { Placement.after(id($0, "w1"), in: $0.sections)! }.summary, "·: u1 u2✓ / Work: w1 w3 w2 / Home: h1 h2 / Archive:", "dropping on the lower half of a note puts the dragged note right after it")
  expectEqual(moved(["w1"]) { Placement.after(id($0, "w3"), in: $0.sections)! }.summary, "·: u1 u2✓ / Work: w2 w3 w1 / Home: h1 h2 / Archive:", "dropping on the lower half of a section's last note puts the dragged note last")
  expectEqual(moved(["w2"]) { Placement.after(id($0, "w1"), in: $0.sections)! }.board, board, "dropping a note on the lower half of the note above it changes nothing")

  let dragged = [id(board, "w2"), id(board, "h1")]
  let carried = (try? JSONDecoder().decode([NoteID].self, from: JSONEncoder().encode(dragged))) ?? []
  expectEqual(carried, dragged, "note ids survive being encoded for a drag and decoded on drop")
}

private func checkSections() {
  let board = sample()

  var added = board
  let created = added.addSection("Later")
  expectEqual(compact(added), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2 / Archive: / Later:", "addSection appends a titled section")
  expectEqual(added.sections.last?.id, created, "addSection returns the new section's id")
  added.add("into later", to: created)
  expectEqual(added.sections.last?.notes.map(\.text), ["into later"], "the returned section id accepts notes")
  added.addSection("  Two\nLines  ")
  expectEqual(added.sections.last?.title, "Two Lines", "a section title is trimmed and kept on one line")

  var renamed = board
  renamed.renameSection(sid(board, "Home"), to: "House\nwork ")
  expectEqual(compact(renamed), "·: u1 u2✓ / Work: w1 w2 w3 / House work: h1 h2 / Archive:", "renameSection changes the title and keeps the notes")
  renamed.renameSection(board.sections[0].id, to: "Nope")
  renamed.renameSection(SectionID(), to: "Nope")
  expectEqual(compact(renamed), "·: u1 u2✓ / Work: w1 w2 w3 / House work: h1 h2 / Archive:", "the untitled section and unknown ids cannot be renamed")
  check(invariantHolds(renamed), "renaming keeps the invariant")

  var deleted = board
  deleted.deleteSection(sid(board, "Work"))
  expectEqual(compact(deleted), "·: u1 u2✓ w1 w2 w3 / Home: h1 h2 / Archive:", "deleting the first titled section moves its notes into the untitled section")
  check(invariantHolds(deleted), "deleting the first titled section keeps the invariant")

  deleted = board
  deleted.deleteSection(sid(board, "Home"))
  expectEqual(compact(deleted), "·: u1 u2✓ / Work: w1 w2 w3 h1 h2 / Archive:", "deleting a middle section appends its notes to the section before it")

  deleted = board
  deleted.deleteSection(sid(board, "Archive"))
  expectEqual(compact(deleted), "·: u1 u2✓ / Work: w1 w2 w3 / Home: h1 h2", "deleting an empty last section just removes it")

  deleted = board
  deleted.deleteSection(board.sections[0].id)
  deleted.deleteSection(SectionID())
  expectEqual(deleted, board, "the untitled section and unknown ids cannot be deleted")

  deleted = board
  for title in ["Archive", "Home", "Work"] { deleted.deleteSection(sid(deleted, title)) }
  expectEqual(compact(deleted), "·: u1 u2✓ w1 w2 w3 h1 h2", "deleting every titled section leaves one untitled section holding every note in order")
  check(invariantHolds(deleted), "deleting every titled section keeps the invariant")
  check(deleted.note(id(board, "h2")) != nil && deleted.section(of: id(board, "h2")) == deleted.sections[0].id, "notes keep their ids across section deletes")
}

private func checkComposerHeading() {
  expectEqual(Board.sectionTitle(inComposerText: "## Docs Review"), "Docs Review", "a composer line that starts with ## names a section")
  expectEqual(Board.sectionTitle(inComposerText: "##   Spaced   "), "Spaced", "the section title is trimmed")
  expectEqual(Board.sectionTitle(inComposerText: "## 日本語の見出し"), "日本語の見出し", "a Japanese title works")
  for text in ["Docs Review", "# Docs Review", "### Deep", "##Docs", "## ", "##", "## one\ntwo", "see ## here", "- ## item"] {
    check(Board.sectionTitle(inComposerText: text) == nil, "not a section title, so a note: \(text.debugDescription)")
  }
}

private func checkFilter() {
  var board = Board()
  board.add("Café au lait")
  let work = board.addSection("Work")
  board.add("Résumé draft\nsecond line about Budget", to: work)
  board.add("日本語のメモ", to: work)
  board.add("がんばる", to: work)
  let home = board.addSection("Home")
  board.add("ＡＢＣ 123", to: home)
  board.add("plain note", to: home)
  board.addSection("Empty")

  func found(_ query: String) -> [String] { texts(board.filtered(by: query)) }

  expectEqual(found("cafe"), ["Café au lait"], "search ignores diacritics")
  expectEqual(found("CAFÉ"), ["Café au lait"], "search ignores case")
  expectEqual(found("resume"), ["Résumé draft\nsecond line about Budget"], "search finds accented text from plain letters")
  expectEqual(found("budget"), ["Résumé draft\nsecond line about Budget"], "search looks at every line of a note")
  expectEqual(found("メモ"), ["日本語のメモ"], "search finds Japanese text")
  expectEqual(found("か"), [], "search does not fold voiced kana into plain kana")
  expectEqual(found("が"), ["がんばる"], "search finds voiced kana")
  expectEqual(found("abc"), ["ＡＢＣ 123"], "search ignores full-width forms")
  expectEqual(found("NOTE"), ["plain note"], "search matches substrings in display order")
  expectEqual(found("a"), ["Café au lait", "Résumé draft\nsecond line about Budget", "ＡＢＣ 123", "plain note"], "results stay in display order")
  expectEqual(found("zzz"), [], "no match gives no notes")

  expectEqual(board.filtered(by: ""), board, "an empty query keeps everything")
  expectEqual(board.filtered(by: "  \n"), board, "a blank query keeps everything")
  expectEqual(found("  cafe "), ["Café au lait"], "surrounding spaces in the query are ignored")

  expectEqual(compact(board.filtered(by: "note")), "·: / Home: plain note", "sections without matches disappear, the untitled one stays")
  expectEqual(compact(board.filtered(by: "zzz")), "·:", "a query with no match leaves only the empty untitled section")
  check(invariantHolds(board.filtered(by: "メモ")) && invariantHolds(board.filtered(by: "zzz")), "filtered boards keep the invariant")
  let match = board.allNotes[1].id
  check(board.filtered(by: "resume").note(match) != nil, "filtered notes keep their ids")
  expectEqual(board.allNotes.count, 6, "filtering does not change the original board")
}

private func checkCopy() {
  var board = sample()
  let multi = board.add("first\nsecond\n\nfourth", to: sid(board, "Archive"))

  expectEqual(board.copyText(ids(board, "h1", "u1", "w2"), asList: false), "u1\n\nw2\n\nh1", "plain copy joins with a blank line in display order")
  expectEqual(board.copyText(ids(board, "h1", "u1", "w2"), asList: true), "- u1\n- w2\n- h1", "list copy makes one dash item per note")
  expectEqual(board.copyText(ids(board, "w1"), asList: false), "w1", "plain copy of one note is its text")
  expectEqual(board.copyText([multi], asList: false), "first\nsecond\n\nfourth", "plain copy keeps a note's own line breaks")
  expectEqual(board.copyText([multi], asList: true), "- first\n  second\n\n  fourth", "list copy indents continuation lines and leaves blank lines empty")
  expectEqual(board.copyText([multi, id(board, "u1")], asList: true), "- u1\n- first\n  second\n\n  fourth", "list copy mixes single and multi-line notes")
  expectEqual(board.copyText(ids(board, "u2"), asList: true), "- u2", "list copy has no checkbox for done notes")
  expectEqual(board.copyText([], asList: false), "", "plain copy of nothing is empty")
  expectEqual(board.copyText([NoteID()], asList: true), "", "list copy of unknown ids is empty")

  var japanese = Board()
  let a = japanese.add("一行目\n二行目")
  let b = japanese.add("別のメモ")
  expectEqual(japanese.copyText([b, a], asList: true), "- 一行目\n  二行目\n- 別のメモ", "list copy handles Japanese text")
  expectEqual(japanese.copyText([b, a], asList: false), "一行目\n二行目\n\n別のメモ", "plain copy handles Japanese text")
}

private func checkInvariantUnderRandomEdits() {
  var board = sample()
  var random = Lcg(state: 42)
  var invariantBroken = false
  var duplicated = false
  var lostNotes = false
  var serial = 0

  for _ in 0..<2000 {
    let notes = board.allNotes
    let before = Set(notes.map(\.id))
    let pickedNotes = Set(notes.filter { _ in random.next(3) == 0 }.map(\.id))
    let target = board.sections[random.next(board.sections.count)].id
    var mayRemoveNotes = false
    switch random.next(11) {
    case 0: serial += 1; board.add("n\(serial)", to: target)
    case 1: board.toggleDone(pickedNotes)
    case 2: board.delete(pickedNotes); mayRemoveNotes = true
    case 3: board.merge(pickedNotes); mayRemoveNotes = true
    case 4: board.move(pickedNotes, to: target)
    case 9: board.move(pickedNotes, to: notes.randomElement(using: &random).map { .before($0.id) } ?? .end(of: target))
    case 5: if let one = notes.randomElement(using: &random) { board.reorder(one.id, to: random.next(6) - 1) }
    case 6: serial += 1; board.addSection("S\(serial)")
    case 7: board.renameSection(target, to: "R\(random.next(100))")
    case 8: board.deleteSection(target)
    default: board.setText("t\(random.next(100))", of: notes.first?.id ?? NoteID())
    }
    let after = board.allNotes.map(\.id)
    if !invariantHolds(board) { invariantBroken = true }
    if Set(after).count != after.count { duplicated = true }
    if !mayRemoveNotes && !before.isSubset(of: Set(after)) { lostNotes = true }
  }
  check(!invariantBroken, "2000 random edits never break the board invariant")
  check(!duplicated, "2000 random edits never duplicate a note")
  check(!lostNotes, "only delete and merge ever remove notes")

  let reloaded = MarkdownFile.parse(MarkdownFile.serialize(board))
  expectEqual(snapshot(reloaded), snapshot(board), "the board left by random edits survives a save and reload")
}
