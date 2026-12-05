import MemoCore
import SwiftUI

/// The drawing window's content: the canvas with the toolbar floating at the bottom and the two save buttons at the top right.
struct DrawingView: View {
  let session: DrawingSession
  @State private var choosingColor = false

  var body: some View {
    let editor = session.editor
    DrawingCanvas(session: session)
      .overlay(alignment: .topTrailing) { saveButtons(canSave: (!editor.isEmpty || session.hasTypedText) && !session.isSaving) }
      .overlay(alignment: .bottom) { toolbar(editor) }
      .frame(minWidth: 560, minHeight: 380)
  }

  private func saveButtons(canSave: Bool) -> some View {
    HStack(spacing: 8) {
      Button("Copy and Save") { session.save(true) }
        .buttonStyle(.bordered)
        .help("Save the drawing as a note and copy the picture to the clipboard (⇧⌘S)")
        .accessibilityIdentifier("copy-and-save")
      Button("Save") { session.save(false) }
        .buttonStyle(.borderedProminent)
        .help("Save the drawing as a note (⌘S)")
        .accessibilityIdentifier("save")
    }
    .controlSize(.large)
    .tint(.memoAccent)
    .disabled(!canSave)
    // They sit on the white sheet, so they are drawn for a light window whatever the system is set to.
    .environment(\.colorScheme, .light)
    .padding(14)
  }

  private func toolbar(_ editor: DrawingEditor) -> some View {
    HStack(spacing: 2) {
      ForEach(DrawingTool.allCases, id: \.self) { tool in
        let isPicked = editor.tool == tool
        Button { session.choose(tool) } label: {
          glyph(of: tool)
            .frame(width: 34, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isPicked ? Color.memoAccent.opacity(0.16) : .clear))
            .foregroundStyle(isPicked ? Color.memoAccent : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(tool.title) (\(String(tool.key).uppercased()))")
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("tool-\(tool.title.lowercased())")
      }
      Divider().frame(height: 20).padding(.horizontal, 6)
      // Typed text that is not a shape yet can be taken back, and would clear what redo holds once it becomes one.
      historyButton("arrow.uturn.backward", "Undo", "⌘Z", enabled: editor.canUndo || session.hasTypedText) { session.undo() }
      historyButton("arrow.uturn.forward", "Redo", "⇧⌘Z", enabled: editor.canRedo && !session.hasTypedText) { session.redo() }
      Divider().frame(height: 20).padding(.horizontal, 6)
      Button { choosingColor.toggle() } label: {
        Circle()
          .fill(editor.color.swiftUI)
          .frame(width: 18, height: 18)
          .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
          .frame(width: 34, height: 30)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Color")
      .accessibilityLabel("Color, \(editor.color.name)")
      .accessibilityIdentifier("color-dot")
      .popover(isPresented: $choosingColor, arrowEdge: .top) { palette(editor.color) }
    }
    .padding(6)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
    .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    .padding(.bottom, 18)
  }

  private func historyButton(_ symbol: String, _ title: String, _ keys: String, enabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .medium))
        .frame(width: 34, height: 30)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .help("\(title) (\(keys))")
    .accessibilityLabel(title)
    .accessibilityIdentifier(title.lowercased())
  }

  /// The text tool is drawn as a letter, since the symbol for it changes with the system language.
  @ViewBuilder private func glyph(of tool: DrawingTool) -> some View {
    if tool == .text {
      Text("T").font(.system(size: 16, weight: .semibold, design: .serif))
    } else {
      Image(systemName: tool.symbol).font(.system(size: 14, weight: .medium))
    }
  }

  private func palette(_ current: DrawingColor) -> some View {
    HStack(spacing: 8) {
      ForEach(DrawingColor.allCases, id: \.self) { color in
        Button {
          session.choose(color)
          choosingColor = false
        } label: {
          Circle()
            .fill(color.swiftUI)
            .frame(width: 22, height: 22)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
            .padding(3)
            .overlay(Circle().strokeBorder(Color.primary, lineWidth: color == current ? 2 : 0))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.name)
        .accessibilityLabel(color.name)
        .accessibilityAddTraits(color == current ? .isSelected : [])
        .accessibilityIdentifier("color-\(color.name.lowercased())")
      }
    }
    .padding(12)
  }
}
