import Foundation

public struct NoteID: Hashable, Sendable, Codable { public let raw: UUID; public init() { raw = UUID() } }
public struct SectionID: Hashable, Sendable { public let raw: UUID; public init() { raw = UUID() } }

/// `text` is Markdown. It may span several lines.
public struct Note: Identifiable, Equatable, Sendable {
  public let id: NoteID
  public var text: String
  public var isDone: Bool
  public init(id: NoteID = NoteID(), text: String, isDone: Bool = false) {
    self.id = id; self.text = text; self.isDone = isDone
  }
}

/// `title == nil` marks the untitled leading section that holds notes written before any heading.
public struct Section: Identifiable, Equatable, Sendable {
  public let id: SectionID
  public var title: String?
  public var notes: [Note]
  public init(id: SectionID = SectionID(), title: String?, notes: [Note] = []) {
    self.id = id; self.title = title; self.notes = notes
  }
}

/// The whole notes file. Invariant: `sections` is never empty, and only `sections[0]` may be untitled.
public struct Board: Equatable, Sendable {
  public private(set) var sections: [Section]
  public init(sections: [Section] = []) {
    self.sections = sections.isEmpty || sections[0].title != nil ? [Section(title: nil)] + sections : sections
  }
}

/// Where moved notes land: just before a note, taking that note's section, or at the end of a section.
public enum Placement: Equatable, Sendable {
  case before(NoteID)
  case end(of: SectionID)
}
