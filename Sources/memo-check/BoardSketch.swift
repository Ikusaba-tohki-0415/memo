import Foundation
import MemoCore

struct NoteSketch: Equatable {
  var text: String
  var done = false
}

struct SectionSketch: Equatable {
  var title: String?
  var notes: [NoteSketch] = []
}

/// A board as a user sees it, the shape the panel and store models work in: titles, texts, done marks and order, no
/// ids. The first section is the untitled one, as in every board.
struct BoardSketch: Equatable {
  var sections: [SectionSketch]

  var notes: [NoteSketch] { sections.flatMap(\.notes) }

  func board() -> Board {
    Board(sections: sections.map { section in
      Section(title: section.title, notes: section.notes.map { Note(text: $0.text, isDone: $0.done) })
    })
  }

  init(sections: [SectionSketch]) {
    self.sections = sections.first.map { $0.title == nil } == true ? sections : [SectionSketch(title: nil)] + sections
  }

  init(_ board: Board) {
    sections = board.sections.map { section in
      SectionSketch(title: section.title, notes: section.notes.map { NoteSketch(text: $0.text, done: $0.isDone) })
    }
  }

  /// Unique single-line texts drawn from `words`, under up to three of `titles`.
  static func random(_ random: inout Lcg, words: [String], titles: [String] = ["Work", "Home", "Ideas"], maxNotes: Int = 4) -> BoardSketch {
    var used = 0
    func notes(_ count: Int) -> [NoteSketch] {
      (0..<count).map { _ in
        used += 1
        return NoteSketch(text: "\(words[random.next(words.count)]) \(used)", done: random.next(3) == 0)
      }
    }
    let untitled = SectionSketch(title: nil, notes: notes(random.next(3)))
    let titled = titles.shuffled(using: &random).prefix(random.next(titles.count + 1)).map {
      SectionSketch(title: $0, notes: notes(random.next(maxNotes + 1)))
    }
    return BoardSketch(sections: [untitled] + titled)
  }
}
