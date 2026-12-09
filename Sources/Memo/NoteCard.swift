import AppKit
import MemoCore
import SwiftUI

struct NoteCard: View {
  let model: PanelModel
  let note: Note
  @State private var fullHeight: CGFloat = 0
  @State private var clampedHeight: CGFloat = 0

  private var isSelected: Bool { model.state.selection.contains(note.id) }
  private var isExpanded: Bool { model.state.expanded.contains(note.id) }
  private var isEditing: Bool { model.state.editingNote == note.id }
  private var isHighlighted: Bool { model.capturer.state == .added(note.id) }
  private var isDropTarget: Bool { model.state.attachDrop == .note(note.id) }
  private var isLong: Bool { isExpanded || fullHeight > clampedHeight + 1 }

  /// The done circle sits above the card rather than inside it, so its clicks never reach the card's
  /// double-click gesture and a click on the card followed by one on the circle toggles instead of editing.
  var body: some View {
    let glyph = note.isDone ? "checkmark.circle.fill" : "circle"
    let (body, attachments) = Attachments.split(note.text)
    let blocks = MarkdownBlock.parse(body)
    ZStack(alignment: .topLeading) {
      Button {
        model.perform(.toggleDone, on: [note.id])
      } label: {
        Image(systemName: glyph)
          .font(.system(size: 14, weight: .regular))
          .foregroundStyle(note.isDone ? Color.memoAccent : Color.secondary.opacity(0.8))
          .frame(width: 16, height: 17)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(note.isDone ? "Mark not done" : "Mark done")
      .accessibilityIdentifier(glyph)
      .padding(.leading, 10)
      .padding(.top, 8)
      .zIndex(1)

      HStack(alignment: .top, spacing: 8) {
        Color.clear.frame(width: 16, height: 17)
        if isEditing {
          DraftField(model: model, prompt: "", axis: .vertical)
            .font(.system(size: 13))
        } else {
          content(blocks, attachments: attachments)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(background)
      .contentShape(RoundedRectangle(cornerRadius: 9))
      .onTapGesture(count: 2) { model.perform(.edit, on: [note.id]) }
      .simultaneousGesture(
        // The click's own flags, not NSEvent.modifierFlags, which is the live keyboard state.
        TapGesture().onEnded { model.click(note.id, modifiers: NSApp.currentEvent?.modifierFlags ?? []) })
    }
    .contextMenu { menu }
    .animation(.easeOut(duration: 0.5), value: isHighlighted)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(spoken(blocks, attachments))
    .accessibilityValue(note.isDone ? "Done" : "")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityAction { model.click(note.id, modifiers: []) }
    .accessibilityAction(named: "Toggle Done") { model.perform(.toggleDone, on: [note.id]) }
    .accessibilityAction(named: "Edit") { model.perform(.edit, on: [note.id]) }
    .accessibilityAction(named: "Delete") { model.perform(.delete, on: [note.id]) }
  }

  /// A note's pictures and files sit above its text, as thumbnails.
  private func content(_ blocks: [MarkdownBlock], attachments: [Attachment]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if !attachments.isEmpty { AttachmentStrip(model: model, attachments: attachments, note: note.id, isOnlyContent: blocks.isEmpty) }
      if !blocks.isEmpty { text(blocks) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .opacity(note.isDone ? 0.45 : 1)
  }

  private func text(_ blocks: [MarkdownBlock]) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      NoteText(blocks: blocks, isCollapsed: !isExpanded, fades: isLong && !isExpanded)
        .font(.system(size: 13))
        .strikethrough(note.isDone)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { clampedHeight = $0 }
        .background(alignment: .topLeading) {
          if !isExpanded {
            NoteText(blocks: blocks, isCollapsed: false)
              .font(.system(size: 13))
              .fixedSize(horizontal: false, vertical: true)
              .hidden()
              .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
          }
        }
      if isLong {
        Button(isExpanded ? "Collapse" : "Expand") { model.perform(.expand, on: [note.id]) }
          .buttonStyle(.plain)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(Color.memoAccent)
      }
    }
  }

  private func spoken(_ blocks: [MarkdownBlock], _ attachments: [Attachment]) -> String {
    let text = MarkdownBlock.plainText(blocks)
    guard !attachments.isEmpty else { return text }
    return (text.isEmpty ? "" : text + ". ") + "Attached: " + attachments.map(\.label).joined(separator: ", ")
  }

  private var background: some View {
    let shape = RoundedRectangle(cornerRadius: 9)
    let fill: Color =
      isHighlighted || isDropTarget
      ? Color.memoAccent.opacity(0.22)
      : isSelected ? Color.memoAccent.opacity(0.11) : Color(nsColor: .controlBackgroundColor).opacity(0.7)
    let emphasized = isSelected || isEditing || isDropTarget
    let stroke: Color = emphasized ? Color.memoAccent.opacity(0.55) : Color.primary.opacity(0.07)
    return shape.fill(fill).strokeBorder(stroke, lineWidth: emphasized ? 1 : 0.5)
  }

  @ViewBuilder private var menu: some View {
    let ids = model.targets(for: note.id)
    item(.copy, ids)
    item(.copyAsList, ids)
    Divider()
    item(.toggleDone, ids)
    if isLong { item(.expand, ids) }
    Divider()
    item(.edit, ids)
    item(.editInWindow, ids)
    Divider()
    item(.merge, ids)
    Menu("Move to") {
      let homes = Set(ids.compactMap(model.visible.section(of:)))
      ForEach(model.board.sections) { section in
        Button(section.displayTitle) { model.move(ids, to: section.id) }
          .disabled(homes == [section.id])
      }
    }
    Divider()
    item(.delete, ids)
  }

  private func item(_ command: NoteCommand, _ ids: Set<NoteID>) -> some View {
    Button(model.title(of: command, for: ids)) { model.perform(command, on: ids) }
      .keyboardShortcut(command.chord?.shortcut)
      .disabled(!model.isEnabled(command, for: ids))
  }
}
