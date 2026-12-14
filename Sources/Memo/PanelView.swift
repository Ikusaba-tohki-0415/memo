import MemoCore
import SwiftUI
import UniformTypeIdentifiers

extension Color {
  static let memoAccent = Color(red: 0.86, green: 0.34, blue: 0.22)
}

struct PanelView: View {
  @Bindable var model: PanelModel
  @FocusState private var field: FocusField?

  var body: some View {
    VStack(spacing: 0) {
      header
      if model.state.confirmingDeleteDone { deleteDoneQuestion }
      notes
      composer
    }
    .tint(.memoAccent)
    .ignoresSafeArea(.container, edges: .top)
    // Files dropped anywhere else in the panel go to the composer, where a drop onto its text field may be taken as text.
    .onDrop(of: UTType.attachableOrText, delegate: FileDropDelegate(model: model, target: .composer, takesText: true))
    .onChange(of: model.state.fieldMoves) {
      // Search and composer always exist. The edit fields are inserted by this same update and focus themselves. The
      // focus is read when the task runs, so an older move applied late cannot undo a newer one.
      Task {
        let (moves, new) = (model.state.fieldMoves, model.state.focus.field)
        let permanent = new == .search || new == .composer ? new : nil
        if field != permanent { field = permanent }
        model.viewApplied(moves)
      }
    }
    .onChange(of: field) { _, new in model.fieldDidChange(new) }
  }

  private var header: some View {
    HStack(spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.secondary)
        TextField("Search", text: $model.query)
          .textFieldStyle(.plain)
          .font(.system(size: 13))
          .focused($field, equals: .search)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))

      Button { model.askToDeleteDone() } label: {
        Image(systemName: "trash")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .disabled(model.doneCount == 0)
      .help(model.doneCount == 0 ? "No done notes to delete" : "Delete \(model.doneCount) done notes")
      .accessibilityLabel("Delete Done Notes")

      Menu {
        Button("New Section") { model.newSection() }
        Button("New Drawing") { model.openDrawing() }
          .keyboardShortcut(Chord("d", .command).shortcut)
        Button(model.prefs.showDone ? "Hide Done" : "Show Done") { model.setShowDone(!model.prefs.showDone) }
        Divider()
        Button("Settings…") { model.openSettings() }
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 26, height: 24)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .accessibilityLabel("More")
    }
    .padding(.horizontal, 12)
    .padding(.top, 14)
    .padding(.bottom, 6)
  }

  /// Asked inside the panel: a sheet takes the keyboard from it, and the input method can hang MEMO on that change.
  private var deleteDoneQuestion: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Delete \(model.doneCount) done \(model.doneCount == 1 ? "note" : "notes")?")
        .font(.system(size: 13, weight: .semibold))
      Text("Done notes in every section are deleted, also hidden ones. Attached files stay. Command-Z brings them back.")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel") { model.state.confirmingDeleteDone = false }
        Button("Delete", role: .destructive) { model.deleteDone() }
          .buttonStyle(.borderedProminent)
          .tint(.red)
      }
      .controlSize(.small)
      .padding(.top, 4)
    }
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    .padding(.horizontal, 12)
    .padding(.bottom, 6)
  }

  private var notes: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          let visible = model.visible
          ForEach(visible.sections) { section in
            SectionHeader(model: model, section: section)
              .id(section.id)
            ForEach(section.notes) { note in
              NoteRow(
                model: model, note: note, look: model.state.look(of: note.id), section: section.id,
                isLast: note.id == section.notes.last?.id)
              .id(note.id)
            }
          }
          if visible.notes.isEmpty { emptyState }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
      }
      .scrollIndicators(.automatic)
      .onChange(of: model.state.selection.cursor) { _, id in
        if let id { proxy.scrollTo(id) }
      }
      // A lazy stack builds only rows on screen, and an edit field can take focus only once its row exists.
      .onChange(of: model.state.editingNote) { _, id in
        if let id { proxy.scrollTo(id) }
      }
      .onChange(of: model.state.renamingSection) { _, id in
        if let id { proxy.scrollTo(id) }
      }
      .onChange(of: model.capturer.state) { _, state in
        if case .added(let id) = state { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } }
      }
    }
  }

  @ViewBuilder private var emptyState: some View {
    let query = model.state.query
    let hidden = model.visible.hiddenDoneCount
    let hiddenNote = hidden == 1 ? "1 done note is hidden." : "\(hidden) done notes are hidden."
    let message =
      switch (query.isEmpty, hidden > 0) {
      case (true, false): "Select text anywhere and double-tap \(model.prefs.captureModifier.symbol) to keep it here."
      case (true, true): hiddenNote
      case (false, false): "No notes match “\(query)”."
      case (false, true): "No open notes match “\(query)”. \(hiddenNote)"
      }
    VStack(spacing: 8) {
      Text(message)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      if hidden > 0 {
        Button("Show Done") { model.setShowDone(true) }
          .buttonStyle(.plain)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.memoAccent)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.top, 40)
  }

  private var composer: some View {
    let dropping = model.state.attachDrop == .composer
    return VStack(alignment: .leading, spacing: 8) {
      if !model.state.pending.isEmpty {
        AttachmentStrip(model: model, attachments: model.state.pending) { model.removePending($0) }
      }
      HStack(alignment: .top, spacing: 8) {
        Button { model.chooseFiles() } label: {
          Image(systemName: "plus")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.primary.opacity(0.08)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Attach files")
        .accessibilityLabel("Attach files")
        .accessibilityIdentifier("attach-files")
        TextField(
          model.titlingNote != nil ? "Add a title to the picture" : "Add a note or a prompt (\(model.targetSection.displayTitle))",
          text: $model.state.draft, axis: .vertical
        )
        .lineLimit(1...8)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused($field, equals: .composer)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(
      RoundedRectangle(cornerRadius: 9)
        .fill(dropping ? Color.memoAccent.opacity(0.14) : Color(nsColor: .controlBackgroundColor).opacity(0.75))
        .strokeBorder(field == .composer || dropping ? Color.memoAccent.opacity(0.6) : Color.primary.opacity(0.1), lineWidth: 1)
    )
    .onDrop(of: UTType.attachableOrText, delegate: FileDropDelegate(model: model, target: .composer, takesText: true))
    .padding(.horizontal, 12)
    .padding(.top, 6)
    .padding(.bottom, 12)
  }
}

struct NoteRow: View {
  static let gap: CGFloat = 6

  let model: PanelModel
  let note: Note
  let look: CardLook
  let section: SectionID
  let isLast: Bool
  @State private var size: CGSize = .zero

  var body: some View {
    NoteCard(model: model, note: note, look: look)
      .simultaneousGesture(
        DragGesture(minimumDistance: 4).onChanged { drag in
          NoteDrag.begin(
            event: NSApp.currentEvent, editing: look.isEditing, pointer: drag.location,
            size: CGSize(width: size.width, height: size.height - Self.gap)
          ) { model.dragItems(note.id) } ended: { model.endDrag(note.id) }
        }
      )
      .padding(.bottom, Self.gap)
      .contentShape(Rectangle())
      .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
      .overlay(alignment: .top) { InsertionMark(model: model, placement: .before(note.id)).offset(y: -Self.gap / 2 - 1) }
      .overlay(alignment: .bottom) {
        if isLast { InsertionMark(model: model, placement: .end(of: section)).offset(y: -Self.gap / 2 + 1) }
      }
      .onDrop(
        of: UTType.notesOrAttachable,
        delegate: NoteDropDelegate(model: model, files: .note(note.id)) { location in
          location.y < (size.height - Self.gap) / 2 ? .before(note.id) : Placement.after(note.id, in: model.visible.sections)
        })
  }
}

struct SectionHeader: View {
  let model: PanelModel
  let section: BoardSection

  var body: some View {
    let isTarget = model.targetSection.id == section.id
    let isDropTarget = model.dropTarget == .end(of: section.id)
    HStack(spacing: 8) {
      if model.state.renamingSection == section.id {
        DraftField(model: model, prompt: "Section name")
          .font(.system(size: 11, weight: .semibold))
          .fixedSize()
      } else {
        Text(section.displayTitle.uppercased())
          .font(.system(size: 10.5, weight: .semibold))
          .tracking(0.7)
          .foregroundStyle(isTarget || isDropTarget ? Color.memoAccent : .secondary)
          .lineLimit(1)
          .layoutPriority(1)
      }
      Rectangle()
        .fill(isDropTarget ? Color.memoAccent : Color.primary.opacity(0.12))
        .frame(minWidth: 16, maxHeight: isDropTarget ? 1.5 : 0.5)
    }
    .padding(.top, 12)
    .padding(.bottom, 8)
    .contentShape(Rectangle())
    .onTapGesture { model.chooseTarget(section.id) }
    .onDrop(of: [.memoNotes], delegate: NoteDropDelegate(model: model) { _ in .end(of: section.id) })
    .contextMenu {
      Button("Rename") { model.beginRename(section.id) }
        .disabled(section.title == nil)
      Button("Delete") { model.deleteSection(section.id) }
        .disabled(section.title == nil)
    }
  }
}

/// A new instance for every edit. A focus state that outlives its field keeps its old value and ignores
/// the next request for it, so each edit gets a state of its own.
struct DraftField: View {
  let model: PanelModel
  let prompt: String
  var axis: Axis = .horizontal
  @FocusState private var focused: Bool

  var body: some View {
    TextField(prompt, text: Bindable(model).state.editDraft, axis: axis)
      .textFieldStyle(.plain)
      .focused($focused)
      .onAppear { Task { focused = true } }
      .onChange(of: focused) { _, isFocused in if !isFocused { model.editorDidLoseFocus() } }
  }
}
