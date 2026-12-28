import AppKit
import MemoCore
import MemoEvents

/// What the panel does with files: take them from a drop, a paste or the picker, hold them in the composer until the
/// note is saved, and send them out with a copy.
extension PanelModel {
  /// Every way a file reaches the composer or an existing note goes through here: a drop, a paste, the + button. The
  /// references are added once the files are in the folder. Tells the user what was attached or why not.
  @discardableResult
  /// `sentBefore` is how many drafts the composer had sent when the files were asked for, if that was before this call.
  /// `lost` is why some of what the user gave never became a source, for the event log.
  func attach(_ sources: [AttachmentSource], to target: AttachTarget, sentBefore: Int? = nil, lost: Fault? = nil) async -> AttachResult {
    guard !sources.isEmpty else { return AttachResult() }
    let sends = sentBefore ?? sentNotes.count
    var result = await copy(sources)
    var target = target
    // A draft sent while the files were on their way gets them in the note it became, as any note would.
    if target == .composer, sentNotes.count > sends, let note = sentNotes[sends] { target = .note(note) }
    switch target {
    case .composer:
      state.pending += result.added
    case .note(let id) where state.editingNote == id && board.note(id) != nil:
      // An open inline edit owns the note's text until it commits, so the reference goes into the draft. An edit left
      // open on a note deleted meanwhile is no home: its file goes the way of any deleted note's.
      if !result.added.isEmpty { state.editDraft = Attachments.append(result.added, to: state.editDraft) }
    case .note(let id):
      // The note was deleted while the files were copied. The copies would be named by nothing.
      if !store.reference(result.added, in: id) {
        result.added.forEach(store.attachments.discard)
        result.added = []
        notify("The note was deleted, so nothing was attached")
        Events.record(.attach, .failed(.noteGone), count: 0)
        return result
      }
    }
    report(result, lost: lost)
    return result
  }

  /// A finished drawing becomes a note of its own in the section the panel aims at, holding nothing but its picture, and
  /// the note shows as a capture's does. Throws what went wrong, such as a folder that cannot be written, so the
  /// drawing window can stay open and keep the drawing.
  @discardableResult
  func addDrawing(_ png: Data) async throws -> NoteID {
    let section = targetSection.id, search = state.query
    let copied = await copy([.image(png, title: "Drawing")])
    return try commitDrawing(copied, to: section, keepingSearch: state.query != search)
  }

  /// The same without waiting, for quitting with a drawing still open.
  @discardableResult
  func addDrawingNow(_ png: Data) throws -> NoteID {
    try commitDrawing(store.attachments.addAll([.image(png, title: "Drawing")]), to: targetSection.id)
  }

  private func commitDrawing(_ copied: AttachResult, to section: SectionID, keepingSearch: Bool = false) throws -> NoteID {
    guard let id = addNote(holding: copied.added, to: section, keepingSearch: keepingSearch) else {
      throw copied.failures.first ?? AttachmentError.unwritable(reason: "the drawing was not saved")
    }
    return id
  }

  /// Edit on a picture in a note opens it in the drawing window to draw on. A file the system cannot decode opens in its
  /// own app instead.
  func editPicture(_ attachment: Attachment, in id: NoteID) {
    let url = store.attachments.fileURL(for: attachment)
    Task {
      guard let picture = await Task.detached(priority: .userInitiated, operation: { DrawingBackdrop(contentsOf: url) }).value else {
        Events.record(.drawingOpen, .failed(.undecodable))
        Events.record(.attachmentOpen, NSWorkspace.shared.open(url) ? .ok : .failed(.openFailed))
        return
      }
      openPicture(attachment, id, picture)
    }
  }

  /// An edited picture joins the attachments folder as a new file named after the original, and note `id`'s reference
  /// moves to it as one undo step, so undo brings the original back. The original file is never touched. When the note
  /// is gone or no longer holds the picture, the edit becomes a note of its own, as a drawing does, and `replaced` is false.
  func saveEditedPicture(_ png: Data, replacing old: Attachment, in id: NoteID) async throws -> (note: NoteID, replaced: Bool) {
    let section = targetSection.id, search = state.query
    let copied = await copy([.data(png, name: AttachmentName.edited(old.name))])
    return try commitEditedPicture(copied, replacing: old, in: id, section: section, keepingSearch: state.query != search)
  }

  /// The same without waiting, for quitting with a picture still being drawn on.
  @discardableResult
  func saveEditedPictureNow(_ png: Data, replacing old: Attachment, in id: NoteID) throws -> (note: NoteID, replaced: Bool) {
    let copied = store.attachments.addAll([.data(png, name: AttachmentName.edited(old.name))])
    return try commitEditedPicture(copied, replacing: old, in: id, section: targetSection.id)
  }

  private func commitEditedPicture(
    _ copied: AttachResult, replacing old: Attachment, in id: NoteID, section: SectionID, keepingSearch: Bool = false
  ) throws -> (note: NoteID, replaced: Bool) {
    guard let new = copied.added.first else {
      throw copied.failures.first ?? AttachmentError.unwritable(reason: "the picture was not saved")
    }
    if state.editingNote == id, board.note(id) != nil {
      // An open inline edit owns the note's text until it commits, so the reference is swapped in its draft.
      if let draft = Attachments.replacing(old, with: new, in: state.editDraft) {
        state.editDraft = draft
        return (id, true)
      }
    } else if store.replaceReference(old, with: new, in: id) {
      return (id, true)
    }
    return (try commitDrawing(copied, to: section, keepingSearch: keepingSearch), false)
  }

  /// A note of nothing but `attached`, as one undo step, shown the way a capture is: a search that would hide it is
  /// cleared, unless `keepingSearch`, for a search the user typed after the note was asked for.
  private func addNote(holding attached: [Attachment], to section: SectionID, keepingSearch: Bool = false) -> NoteID? {
    guard let id = store.addNote(referencing: attached, to: section) else { return nil }
    if !keepingSearch { query = "" }
    capturer.highlight(id)
    return id
  }

  /// Files are copied off the main thread, so a big one from a slow disk does not freeze the panel.
  private func copy(_ sources: [AttachmentSource]) async -> AttachResult {
    let folder = store.attachments
    let result = await Task.detached(priority: .userInitiated) { folder.addAll(sources) }.value
    await copyLanding?()
    return result
  }

  /// A drop of files and pictures. `items` were read from the drag pasteboard during the drop, and `promises` were asked
  /// for then, for items that had neither a file nor picture bytes. When nothing attaches, the message names what the
  /// drag carried and why it was not used. Dropped on an empty composer, the files are a note at once, in the section
  /// the panel aims at when they land; while a note is being typed they wait with it.
  func drop(_ items: [DroppedItem], promises: AttachmentIntake.PromisedFiles? = nil, onto target: AttachTarget) {
    state.attachDrop = nil
    let newNoteSection = target == .composer && state.pending.isEmpty && state.draft.allSatisfy(\.isWhitespace) ? targetSection.id : nil
    let composerHadKeyboard = state.focus == .composer
    // A stale selection is pruned now, not by the first key of the title, which would end the titling.
    reconcile()
    // A new drop is the panel moving on: an earlier picture no longer takes the next text as its title.
    moveOn()
    let generation = state.dropGeneration, revision = store.revision, fieldMoves = state.fieldMoves, search = state.query
    let sends = sentNotes.count
    Task {
      var (sources, undecodable) = await Task.detached(priority: .userInitiated) { AttachmentIntake.sources(from: items) }.value
      let promised = await promises?.files() ?? []
      sources += promised.map { .file($0) }
      let types = items.map { "[" + $0.types.joined(separator: ",") + "]" }.joined(separator: " ")
      Diagnostics.drop.notice(
        "items=\(items.count, privacy: .public) promises=\(promises?.expected ?? 0, privacy: .public) received=\(promised.count, privacy: .public) sources=\(sources.count, privacy: .public) undecodable=\(undecodable, privacy: .public) types=\(types, privacy: .public)"
      )
      let lost: Fault? = !undecodable.isEmpty ? .undecodable : promised.count < (promises?.expected ?? 0) ? .promiseFailed : nil
      if sources.isEmpty {
        notify(DropContents.refusal(items, undecodable: undecodable, promiseFailed: (promises?.expected ?? 0) > 0))
        Events.record(.attach, .failed(lost ?? .nothingUsable), count: 0)
      } else if let newNoteSection {
        let result = await copy(sources)
        // The empty composer the drop landed on gives the list the keyboard, so Command-Z takes the note back rather than
        // going to the field. Not when the keyboard left the composer while the files were copied, though typing reopened it.
        // Only pictures take a title this way, and only if nothing ended the drop while its files were copied. Asked
        // before the note is added, since adding it clears a search.
        let undisturbed = generation == state.dropGeneration
        let titles = undisturbed && revision == store.revision && result.added.allSatisfy { $0.kind == .image }
        let note = addNote(holding: result.added, to: newNoteSection, keepingSearch: state.query != search)
        if let note, titles { state.titling = Titling(note: note, pictures: result.added, revision: store.revision) }
        if note != nil, undisturbed, composerHadKeyboard, state.fieldMoves == fieldMoves, state.draft.allSatisfy(\.isWhitespace), state.pending.isEmpty {
          setFocus(.list)
        }
        report(result, lost: lost)
      } else {
        await attach(sources, to: target, sentBefore: sends, lost: lost)
      }
      promises?.discard()
    }
  }

  /// Text dropped on the composer, which its text field would take at the drop point if it took drops at all.
  func dropText(_ provider: NSItemProvider) {
    state.attachDrop = nil
    let fieldMoves = state.fieldMoves
    Task {
      guard let text = await AttachmentIntake.text(from: provider) else { return Events.record(.textDrop, .failed(.unreadable)) }
      guard !text.allSatisfy(\.isWhitespace) else { return Events.record(.textDrop, .failed(.nothingUsable)) }
      // The keyboard goes to the composer only if the user has not taken it elsewhere while the text was on its way.
      if state.fieldMoves == fieldMoves { setFocus(.composer) }
      state.draft += state.draft.isEmpty ? text : "\n" + text
      Events.record(.textDrop)
    }
  }

  /// ⌘V. Files and pictures on the clipboard attach, and the text field pastes anything else itself. Returns the text
  /// for the key handler to insert at the cursor beside the files, and whether the key was handled at all.
  func paste() -> (handled: Bool, insert: String?) {
    let contents = AttachmentIntake.contents(of: pasteboard)
    guard case .attach(let text) = contents.intent, !contents.fileURLs.isEmpty || contents.hasImage else { return (false, nil) }
    let target: AttachTarget
    var insert: String?
    switch state.focus {
    case .editNote(let id, _):
      // The files are added to the draft once they are copied, so any text goes in first.
      if let text { state.editDraft += text }
      target = .note(id)
    case .composer:
      target = .composer
      insert = text
    case .list:
      // Typing in the list starts a note, and so does pasting.
      setFocus(.composer)
      if let text { state.draft += state.draft.isEmpty ? text : "\n" + text }
      target = .composer
    case .search, .renameSection:
      return (false, nil)
    }
    // Counted now: a Return before the task starts sends the draft these files belong to.
    let sends = sentNotes.count, board = pasteboard.name
    Task {
      let sources = await Task.detached(priority: .userInitiated) { AttachmentIntake.sources(fromPasteboardNamed: board, contents: contents) }.value
      if sources.isEmpty { Events.record(.attach, .failed(.nothingUsable), count: 0) }
      await attach(sources, to: target, sentBefore: sends)
    }
    return (true, insert)
  }

  /// The + button.
  func chooseFiles() {
    willOpenPicker()
    Task {
      let urls = await AttachmentIntake.chooseFiles()
      focusPanel()
      setFocus(.composer)
      if urls.isEmpty { Events.record(.attach, .skipped(.cancelled)) }
      await attach(urls.map { .file($0) }, to: .composer)
    }
  }

  /// Taking back an attachment the note does not hold yet deletes its copy, since nothing else refers to it.
  func removePending(_ attachment: Attachment) {
    guard let index = state.pending.firstIndex(of: attachment) else { return }
    state.pending.remove(at: index)
    store.attachments.discard(attachment)
  }

  /// What a card drag carries: the notes, for moving them in the panel, and their text and every file for other apps.
  func dragItems(_ id: NoteID) -> [NSPasteboardItem] {
    let ids = Diagnostics.drag.withIntervalSignpost("beginDrag") { beginDrag(id) }
    let folder = store.attachments
    let content = Diagnostics.drag.withIntervalSignpost("dragContent") { board.dragContent(ids, hasFile: folder.exists) }
    let files = AttachmentIntake.dragCopies(of: content.files.map { folder.fileURL(for: $0) })
    Diagnostics.drop.notice(
      "drag out notes=\(ids.count, privacy: .public) text=\(content.text?.count ?? 0, privacy: .public) files=\(files.count, privacy: .public)")
    return NoteDrag.items(for: ids, text: content.text, files: files)
  }

  /// The attachment's file as a full path on the clipboard, as text.
  func copyPath(of attachment: Attachment) {
    pasteboard.clearContents()
    let copied = pasteboard.setString(store.attachments.fileURL(for: attachment).path, forType: .string)
    notify("Copied path")
    Events.record(.attachmentCopyPath, copied ? .ok : .failed(.clipboardRefused))
  }

  /// Text to the clipboard as it always was, and the notes' files with it as file URLs. Returns how it went, for the
  /// event log: a copy that leaves out a missing file is a failure.
  @discardableResult
  func copyToClipboard(_ ids: Set<NoteID>, asList: Bool) -> Outcome {
    let folder = store.attachments
    let content = board.copyContent(ids, asList: asList, hasFile: folder.exists)
    let written = AttachmentIntake.write(text: content.text, files: content.attachments.map(folder.fileURL(for:)), to: pasteboard)
    var message = ids.count == 1 ? "Copied" : "Copied \(ids.count) notes"
    let missing = content.missing.count
    if missing > 0 { message += ", \(missing) attachment\(missing == 1 ? " is" : "s are") missing" }
    notify(message)
    return !written ? .failed(.clipboardRefused) : missing > 0 ? .failed(.notFound) : .ok
  }

  private func report(_ result: AttachResult, lost: Fault? = nil) {
    Events.record(.attach, result.outcome(lost: lost), count: result.added.count)
    let added = result.added.count
    let attached = "Attached \(added) file\(added == 1 ? "" : "s")"
    switch (added > 0, result.failures.first) {
    case (true, nil): notify(attached)
    case (true, let failure?): notify("\(attached). \(failure.localizedDescription)")
    case (false, let failure?): notify(failure.localizedDescription)
    case (false, nil): break
    }
  }
}
